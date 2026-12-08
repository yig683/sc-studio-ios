//! iOS ses indirme ve MP3 dönüştürme hattı (saf Rust: Symphonia + LAME, başarısız
//! olursa Apple AVAssetReader PCM geri dönüşü).

use crate::sc::StreamSource;
use crate::state::AppState;
use anyhow::{anyhow, Context, Result};
use mp3lame_encoder::{Bitrate, Builder, FlushGap, InterleavedPcm, MonoPcm, Quality, VbrMode};
use reqwest::Url;
use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use symphonia::core::audio::{SampleBuffer, SignalSpec};
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;
use tokio::io::AsyncWriteExt;

#[derive(Debug, Clone, PartialEq)]
pub struct HlsMediaPlaylist {
    pub init_uri: Option<String>,
    pub segments: Vec<(String, f64)>,
}

fn strip_quotes(s: &str) -> &str {
    let t = s.trim();
    t.strip_prefix('"')
        .and_then(|x| x.strip_suffix('"'))
        .unwrap_or(t)
}

fn resolve_url(base: Option<&Url>, raw: &str) -> String {
    let trimmed = raw.trim();
    if let Some(b) = base {
        b.join(trimmed)
            .map(|u| u.to_string())
            .unwrap_or_else(|_| trimmed.to_string())
    } else {
        trimmed.to_string()
    }
}

fn extract_uri_attr(line: &str) -> Option<&str> {
    let pos = line.find("URI=\"")?;
    let rest = &line[pos + 5..];
    let end = rest.find('"')?;
    Some(&rest[..end])
}

/// Uyarlanabilir master HLS oynatma listesinde (`#EXT-X-STREAM-INF`) en yüksek
/// bant genişliğine sahip akış adresini seçer.
pub fn parse_master_best_variant(body: &str, base_url: &str) -> Option<String> {
    let base = Url::parse(base_url).ok();
    let mut best: Option<(u64, String)> = None;
    let mut pending_bw: Option<u64> = None;

    for line in body.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(attrs) = trimmed.strip_prefix("#EXT-X-STREAM-INF:") {
            let mut bw = 1u64;
            for part in attrs.split(',') {
                let p = part.trim();
                if let Some(val) = p.strip_prefix("BANDWIDTH=") {
                    if let Ok(n) = strip_quotes(val).parse::<u64>() {
                        bw = n;
                    }
                }
            }
            pending_bw = Some(bw);
        } else if trimmed.starts_with('#') {
            continue;
        } else if let Some(bw) = pending_bw.take() {
            let url = resolve_url(base.as_ref(), trimmed);
            if best.as_ref().map_or(true, |(cur_bw, _)| bw > *cur_bw) {
                best = Some((bw, url));
            }
        }
    }

    best.map(|(_, url)| url)
}

/// Medya HLS oynatma listesini (`#EXT-X-MAP`, `#EXTINF`, bölüm adresleri) ayrıştırır.
pub fn parse_media_playlist(body: &str, base_url: &str) -> HlsMediaPlaylist {
    let base = Url::parse(base_url).ok();
    let mut init_uri: Option<String> = None;
    let mut segments: Vec<(String, f64)> = Vec::new();
    let mut pending_dur = 0.0f64;

    for line in body.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if trimmed.starts_with("#EXT-X-MAP:") {
            if let Some(u) = extract_uri_attr(trimmed) {
                init_uri = Some(resolve_url(base.as_ref(), u));
            }
        } else if let Some(rest) = trimmed.strip_prefix("#EXTINF:") {
            let num_part = rest.split(',').next().unwrap_or("0").trim();
            pending_dur = num_part.parse::<f64>().unwrap_or(0.0).max(0.0);
        } else if trimmed.starts_with('#') {
            continue;
        } else {
            let url = resolve_url(base.as_ref(), trimmed);
            segments.push((url, pending_dur));
            pending_dur = 0.0;
        }
    }

    HlsMediaPlaylist { init_uri, segments }
}

fn infer_ext_hint(url: &str, default_ext: &str) -> String {
    let path_last = Url::parse(url)
        .ok()
        .and_then(|u| u.path_segments().and_then(|s| s.last()).map(str::to_string))
        .unwrap_or_else(|| {
            url.split(['?', '#'])
                .next()
                .unwrap_or("")
                .rsplit('/')
                .next()
                .unwrap_or("")
                .to_string()
        });
    let ext = path_last
        .rsplit_once('.')
        .map(|(_, e)| e.to_ascii_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "mp4" | "m4a" | "m4s" | "fmp4" | "cmfa" => "mp4".to_string(),
        "mp3" => "mp3".to_string(),
        "aac" => "aac".to_string(),
        "ogg" | "oga" | "opus" => "ogg".to_string(),
        "wav" => "wav".to_string(),
        "flac" => "flac".to_string(),
        "ts" | "mpegts" => "ts".to_string(),
        _ => default_ext.to_string(),
    }
}

fn strip_leading_id3v2(data: &[u8]) -> &[u8] {
    if data.len() >= 10 && &data[..3] == b"ID3" {
        let size = ((data[6] as usize & 0x7f) << 21)
            | ((data[7] as usize & 0x7f) << 14)
            | ((data[8] as usize & 0x7f) << 7)
            | (data[9] as usize & 0x7f);
        let footer = if (data[5] & 0x10) != 0 { 10 } else { 0 };
        let total = 10usize.saturating_add(size).saturating_add(footer);
        if total < data.len() {
            return &data[total..];
        }
    }
    data
}

async fn update_progress(state: &Arc<AppState>, ratio: f64, index: usize, total: usize) {
    if total == 0 {
        return;
    }
    let clamped = ratio.clamp(0.0, 1.0);
    let overall = ((index.saturating_sub(1)) as f64 + clamped) / total as f64;
    state.curator.write().await.progress = overall as f32;
}

async fn resolve_hls_playlist(state: &Arc<AppState>, url: &str) -> Result<HlsMediaPlaylist> {
    let mut cur_url = url.to_string();
    for _ in 0..3 {
        if state.cancel_download.load(Ordering::SeqCst) {
            return Err(anyhow!("İndirme durduruldu"));
        }
        let resp = state
            .sc
            .fetch_audio_response(&cur_url, None)
            .await
            .map_err(|e| anyhow!(e))?;
        let final_url = resp.url().to_string();
        let body = resp.text().await.map_err(|e| anyhow!("HLS listesi okunamadı: {e}"))?;
        if body.contains("#EXT-X-STREAM-INF:") {
            if let Some(variant) = parse_master_best_variant(&body, &final_url) {
                cur_url = variant;
                continue;
            }
        }
        return Ok(parse_media_playlist(&body, &final_url));
    }
    Err(anyhow!("HLS listesi çözümlenemedi"))
}

async fn stream_response_to_file(
    state: &Arc<AppState>,
    url: &str,
    dest: &Path,
    expected_duration: f64,
    index: usize,
    total: usize,
    max_progress: f64,
) -> Result<()> {
    let mut resp = state
        .sc
        .fetch_audio_response(url, None)
        .await
        .map_err(|e| anyhow!(e))?;
    let total_bytes = resp.content_length().unwrap_or(0);
    let mut file = tokio::fs::File::create(dest)
        .await
        .context("geçici ses dosyası oluşturulamadı")?;
    let mut written: u64 = 0;

    while let Some(chunk) = resp.chunk().await.map_err(|e| anyhow!("akış okunamadı: {e}"))? {
        if state.cancel_download.load(Ordering::SeqCst) {
            return Err(anyhow!("İndirme durduruldu"));
        }
        file.write_all(&chunk).await?;
        written += chunk.len() as u64;
        if total > 0 && total_bytes > 0 {
            let r = (written as f64 / total_bytes as f64) * max_progress;
            update_progress(state, r, index, total).await;
        } else if total > 0 && expected_duration > 0.0 {
            let approx = (written as f64 / (expected_duration * 20_000.0)).min(1.0) * max_progress;
            update_progress(state, approx, index, total).await;
        }
    }
    file.flush().await?;
    Ok(())
}

pub fn decode_with_symphonia_to_mp3(
    input_path: &Path,
    output_path: &Path,
    ext_hint: &str,
    bitrate_kbps: u16,
    max_secs: Option<f64>,
    cancel: Option<&AtomicBool>,
    mut on_seconds: Option<&mut dyn FnMut(f64)>,
) -> Result<()> {
    let file = File::open(input_path).context("ses dosyası açılamadı")?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if !ext_hint.is_empty() {
        hint.with_extension(ext_hint);
    }

    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|e| anyhow!("ses biçimi tanınamadı: {e}"))?;

    let mut format = probed.format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
        .ok_or_else(|| anyhow!("ses akışı bulunamadı"))?;
    let track_id = track.id;

    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|e| anyhow!("ses çözücü başlatılamadı: {e}"))?;

    let out_file = File::create(output_path).context("MP3 çıktısı oluşturulamadı")?;
    let mut writer = BufWriter::new(out_file);

    let mut encoder: Option<mp3lame_encoder::Encoder> = None;
    let mut enc_channels: usize = 0;
    let mut enc_rate: u32 = 44_100;
    let mut sample_buf: Option<SampleBuffer<i16>> = None;
    let mut sample_spec: Option<SignalSpec> = None;
    let mut downmix: Vec<i16> = Vec::new();
    let mut mp3_out: Vec<u8> = Vec::new();
    let mut encoded_frames: u64 = 0;
    let mut max_frames: Option<u64> = None;

    let bitrate = if bitrate_kbps >= 256 {
        Bitrate::Kbps320
    } else {
        Bitrate::Kbps128
    };

    loop {
        if cancel.map_or(false, |c| c.load(Ordering::SeqCst)) {
            return Err(anyhow!("İndirme durduruldu"));
        }

        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymphoniaError::IoError(ref e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(SymphoniaError::ResetRequired) => {
                if encoded_frames > 0 {
                    break;
                }
                continue;
            }
            Err(SymphoniaError::IoError(_)) if encoded_frames > 0 => break,
            Err(e) => return Err(anyhow!("paket okuma hatası: {e}")),
        };

        if packet.track_id() != track_id {
            continue;
        }

        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(SymphoniaError::IoError(_)) if encoded_frames > 0 => break,
            Err(e) => return Err(anyhow!("ses çözme hatası: {e}")),
        };

        let spec = *decoded.spec();
        let src_channels = spec.channels.count().max(1);
        let target_channels = src_channels.min(2);

        if encoder.is_none() {
            enc_channels = target_channels;
            enc_rate = spec.rate.max(8_000);
            if let Some(lim) = max_secs.filter(|s| *s > 0.0) {
                max_frames = Some((lim * enc_rate as f64).round() as u64);
            }
            let mut b = Builder::new().ok_or_else(|| anyhow!("LAME oluşturulamadı"))?;
            b.set_num_channels(enc_channels as u8)
                .map_err(|e| anyhow!("LAME kanal hatası: {e:?}"))?;
            b.set_sample_rate(enc_rate)
                .map_err(|e| anyhow!("LAME örnekleme hatası: {e:?}"))?;
            b.set_brate(bitrate)
                .map_err(|e| anyhow!("LAME bit hızı hatası: {e:?}"))?;
            b.set_quality(Quality::Good)
                .map_err(|e| anyhow!("LAME kalite hatası: {e:?}"))?;
            b.set_vbr_mode(VbrMode::Off)
                .map_err(|e| anyhow!("LAME CBR hatası: {e:?}"))?;
            b.set_to_write_vbr_tag(false)
                .map_err(|e| anyhow!("LAME etiket ayarı hatası: {e:?}"))?;
            encoder = Some(
                b.build()
                    .map_err(|e| anyhow!("LAME başlatılamadı: {e:?}"))?,
            );
        }

        let cap = decoded.capacity() as u64;
        let sb = match sample_buf {
            Some(ref mut existing)
                if existing.capacity() >= decoded.capacity() && sample_spec == Some(spec) =>
            {
                existing
            }
            _ => {
                sample_spec = Some(spec);
                sample_buf = Some(SampleBuffer::<i16>::new(cap, spec));
                sample_buf.as_mut().unwrap()
            }
        };
        sb.copy_interleaved_ref(decoded);

        let all_samples = sb.samples();
        let available_frames = all_samples.len() / src_channels;
        if available_frames == 0 {
            continue;
        }

        let take_frames = if let Some(limit) = max_frames {
            if encoded_frames >= limit {
                break;
            }
            available_frames.min((limit - encoded_frames) as usize)
        } else {
            available_frames
        };

        let pcm_slice = &all_samples[..take_frames * src_channels];
        let enc = encoder.as_mut().unwrap();
        mp3_out.clear();
        mp3_out.reserve(mp3lame_encoder::max_required_buffer_size(take_frames));

        let written_bytes = if src_channels == 1 {
            enc.encode(MonoPcm(pcm_slice), mp3_out.spare_capacity_mut())
                .map_err(|e| anyhow!("MP3 kodlama hatası: {e:?}"))?
        } else if src_channels == 2 {
            enc.encode(InterleavedPcm(pcm_slice), mp3_out.spare_capacity_mut())
                .map_err(|e| anyhow!("MP3 kodlama hatası: {e:?}"))?
        } else {
            downmix.clear();
            downmix.reserve(take_frames * 2);
            for frame in pcm_slice.chunks_exact(src_channels) {
                downmix.push(frame[0]);
                downmix.push(frame[1]);
            }
            enc.encode(InterleavedPcm(&downmix), mp3_out.spare_capacity_mut())
                .map_err(|e| anyhow!("MP3 kodlama hatası: {e:?}"))?
        };
        unsafe {
            mp3_out.set_len(written_bytes);
        }
        writer.write_all(&mp3_out)?;
        encoded_frames += take_frames as u64;

        if let Some(ref mut cb) = on_seconds {
            cb(encoded_frames as f64 / enc_rate as f64);
        }

        if let Some(limit) = max_frames {
            if encoded_frames >= limit {
                break;
            }
        }
    }

    let Some(mut enc) = encoder else {
        return Err(anyhow!("ses örneği çözülemedi"));
    };

    mp3_out.clear();
    mp3_out.reserve(mp3lame_encoder::max_required_buffer_size(0));
    let flushed = enc
        .flush::<FlushGap>(mp3_out.spare_capacity_mut())
        .map_err(|e| anyhow!("MP3 sonlandırma hatası: {e:?}"))?;
    unsafe {
        mp3_out.set_len(flushed);
    }
    if flushed > 0 {
        writer.write_all(&mp3_out)?;
    }
    writer.flush()?;
    Ok(())
}

/// Akışı indirir ve hedef yola MP3 olarak yazar.
pub async fn download_and_convert_to_mp3(
    state: &Arc<AppState>,
    source: &StreamSource,
    out: &Path,
    duration_secs: f64,
    index: usize,
    total: usize,
    bitrate_kbps: u16,
    max_secs: Option<f64>,
) -> Result<()> {
    if state.cancel_download.load(Ordering::SeqCst) {
        return Err(anyhow!("İndirme durduruldu"));
    }

    // 1) Kaynak zaten MP3 ise doğrudan kaydet (yeniden kodlama kaybı yok).
    if source.mp3 && max_secs.is_none() {
        if !source.hls {
            stream_response_to_file(state, &source.url, out, duration_secs, index, total, 1.0)
                .await?;
            if !out.is_file() || std::fs::metadata(out)?.len() < 1024 {
                return Err(anyhow!("çıktı dosyası oluşmadı"));
            }
            return Ok(());
        } else if let Ok(playlist) = resolve_hls_playlist(state, &source.url).await {
            if playlist.init_uri.is_none() && !playlist.segments.is_empty() {
                let mut f = tokio::fs::File::create(out)
                    .await
                    .context("çıktı MP3 oluşturulamadı")?;
                let seg_count = playlist.segments.len();
                let mut ok = true;
                for (i, (seg_url, _)) in playlist.segments.iter().enumerate() {
                    if state.cancel_download.load(Ordering::SeqCst) {
                        return Err(anyhow!("İndirme durduruldu"));
                    }
                    let Ok(resp) = state.sc.fetch_audio_response(seg_url, None).await else {
                        ok = false;
                        break;
                    };
                    let Ok(bytes) = resp.bytes().await else {
                        ok = false;
                        break;
                    };
                    let slice = if i == 0 {
                        bytes.as_ref()
                    } else {
                        strip_leading_id3v2(bytes.as_ref())
                    };
                    if f.write_all(slice).await.is_err() {
                        ok = false;
                        break;
                    }
                    update_progress(state, (i + 1) as f64 / seg_count as f64, index, total).await;
                }
                if ok && f.flush().await.is_ok() {
                    if out.is_file() && std::fs::metadata(out).map(|m| m.len() >= 1024).unwrap_or(false) {
                        return Ok(());
                    }
                }
                let _ = std::fs::remove_file(out);
            }
        }
    }

    // 2) Genel yol: akışı geçici dosyaya indir → Symphonia (+ iOS AVAssetReader yedeği) → MP3.
    let tmp_in = out.with_extension(format!("{}.src", std::process::id()));
    let _ = std::fs::remove_file(&tmp_in);

    let ext_hint = if source.hls {
        let playlist = resolve_hls_playlist(state, &source.url).await?;
        let mut chosen_segments = Vec::new();
        if let Some(lim) = max_secs {
            let mut acc = 0.0f64;
            for (u, dur) in &playlist.segments {
                chosen_segments.push(u.clone());
                acc += if *dur > 0.0 { *dur } else { 8.0 };
                if acc >= lim + 6.0 {
                    break;
                }
            }
        } else {
            for (u, _) in &playlist.segments {
                chosen_segments.push(u.clone());
            }
        }
        if chosen_segments.is_empty() && playlist.init_uri.is_none() {
            return Err(anyhow!("HLS oynatma listesinde ses bölümü bulunamadı"));
        }

        let mut f = tokio::fs::File::create(&tmp_in)
            .await
            .context("geçici HLS dosyası oluşturulamadı")?;
        if let Some(ref init_u) = playlist.init_uri {
            let resp = state
                .sc
                .fetch_audio_response(init_u, None)
                .await
                .map_err(|e| anyhow!(e))?;
            let bytes = resp.bytes().await.map_err(|e| anyhow!("init segmenti okunamadı: {e}"))?;
            f.write_all(&bytes).await?;
        }

        let seg_total = chosen_segments.len().max(1);
        for (i, seg_u) in chosen_segments.iter().enumerate() {
            if state.cancel_download.load(Ordering::SeqCst) {
                let _ = std::fs::remove_file(&tmp_in);
                return Err(anyhow!("İndirme durduruldu"));
            }
            let resp = state
                .sc
                .fetch_audio_response(seg_u, None)
                .await
                .map_err(|e| anyhow!(e))?;
            let bytes = resp
                .bytes()
                .await
                .map_err(|e| anyhow!("bölüm indirilemedi: {e}"))?;
            f.write_all(&bytes).await?;
            update_progress(state, 0.70 * ((i + 1) as f64 / seg_total as f64), index, total).await;
        }
        f.flush().await?;

        if let Some(ref init_u) = playlist.init_uri {
            infer_ext_hint(init_u, "mp4")
        } else if let Some(first) = chosen_segments.first() {
            infer_ext_hint(first, if source.mp3 { "mp3" } else { "mp4" })
        } else {
            "mp4".to_string()
        }
    } else {
        stream_response_to_file(state, &source.url, &tmp_in, duration_secs, index, total, 0.70)
            .await?;
        infer_ext_hint(&source.url, if source.mp3 { "mp3" } else { "mp4" })
    };

    let state_cl = Arc::clone(state);
    let tmp_cl = tmp_in.clone();
    let out_cl = out.to_path_buf();
    let res = tokio::task::spawn_blocking(move || {
        let rt_handle = tokio::runtime::Handle::try_current().ok();
        let mut last_prog_pct: i32 = -1;
        let mut cb = |secs: f64| {
            if total > 0 && duration_secs > 0.0 {
                let ratio = (secs / duration_secs).clamp(0.0, 1.0);
                let pct = (ratio * 100.0) as i32;
                if pct != last_prog_pct && pct % 4 == 0 {
                    last_prog_pct = pct;
                    let overall =
                        ((index.saturating_sub(1)) as f64 + 0.70 + 0.30 * ratio) / total as f64;
                    if let Some(ref h) = rt_handle {
                        let st = Arc::clone(&state_cl);
                        h.spawn(async move {
                            st.curator.write().await.progress = overall as f32;
                        });
                    } else if let Ok(mut c) = state_cl.curator.try_write() {
                        c.progress = overall as f32;
                    }
                }
            }
        };

        let first = decode_with_symphonia_to_mp3(
            &tmp_cl,
            &out_cl,
            &ext_hint,
            bitrate_kbps,
            max_secs,
            Some(&state_cl.cancel_download),
            Some(&mut cb),
        );

        #[cfg(target_os = "ios")]
        if first.is_err() && !state_cl.cancel_download.load(Ordering::SeqCst) {
            let _ = std::fs::remove_file(&out_cl);
            let wav_path = out_cl.with_extension(format!("{}.wav", std::process::id()));
            let _ = std::fs::remove_file(&wav_path);
            let native_res = crate::ios::decode_to_wav_native(
                &tmp_cl,
                &wav_path,
                max_secs.unwrap_or(0.0),
            );
            if native_res.is_ok() {
                let second = decode_with_symphonia_to_mp3(
                    &wav_path,
                    &out_cl,
                    "wav",
                    bitrate_kbps,
                    max_secs,
                    Some(&state_cl.cancel_download),
                    Some(&mut cb),
                );
                let _ = std::fs::remove_file(&wav_path);
                return second;
            }
            let _ = std::fs::remove_file(&wav_path);
        }

        first
    })
    .await
    .map_err(|e| anyhow!("dönüştürme görevi çöktü: {e}"))?;

    let _ = std::fs::remove_file(&tmp_in);
    res?;

    if !out.is_file() || std::fs::metadata(out)?.len() < 1024 {
        return Err(anyhow!("çıktı dosyası oluşmadı"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_master_picks_highest_bandwidth_variant() {
        let master = "\
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS=\"opus\"
low/64.m3u8?k=1
#EXT-X-STREAM-INF:BANDWIDTH=160000,CODECS=\"mp4a.40.2\"
https://cf-hls-media.sndcdn.com/hi/160.m3u8?Policy=a+b
#EXT-X-STREAM-INF:BANDWIDTH=96000,CODECS=\"mp4a.40.2\"
mid/96.m3u8";
        let got = parse_master_best_variant(master, "https://cf-hls-media.sndcdn.com/abr/master.m3u8")
            .unwrap();
        assert_eq!(got, "https://cf-hls-media.sndcdn.com/hi/160.m3u8?Policy=a+b");
    }

    #[test]
    fn parse_media_playlist_parses_ext_x_map_and_segments() {
        let media = "\
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MAP:URI=\"init/0.mp4?a=1\"
#EXTINF:9.5,
seg/1.m4s?x=1
#EXTINF:8.25,
https://cdn.example.com/seg/2.m4s
#EXT-X-ENDLIST";
        let parsed = parse_media_playlist(media, "https://cf-hls-media.sndcdn.com/track/list.m3u8");
        assert_eq!(
            parsed.init_uri.as_deref(),
            Some("https://cf-hls-media.sndcdn.com/track/init/0.mp4?a=1")
        );
        assert_eq!(parsed.segments.len(), 2);
        assert_eq!(
            parsed.segments[0].0,
            "https://cf-hls-media.sndcdn.com/track/seg/1.m4s?x=1"
        );
        assert!((parsed.segments[0].1 - 9.5).abs() < 1e-6);
        assert_eq!(parsed.segments[1].0, "https://cdn.example.com/seg/2.m4s");
        assert!((parsed.segments[1].1 - 8.25).abs() < 1e-6);
    }

    fn write_test_wav(path: &Path, sample_rate: u32, channels: u16, duration_secs: f64) {
        let frames = (sample_rate as f64 * duration_secs) as usize;
        let data_bytes = (frames * channels as usize * 2) as u32;
        let mut f = File::create(path).unwrap();
        f.write_all(b"RIFF").unwrap();
        f.write_all(&(36 + data_bytes).to_le_bytes()).unwrap();
        f.write_all(b"WAVE").unwrap();
        f.write_all(b"fmt ").unwrap();
        f.write_all(&16u32.to_le_bytes()).unwrap();
        f.write_all(&1u16.to_le_bytes()).unwrap();
        f.write_all(&channels.to_le_bytes()).unwrap();
        f.write_all(&sample_rate.to_le_bytes()).unwrap();
        let byte_rate = sample_rate * channels as u32 * 2;
        f.write_all(&byte_rate.to_le_bytes()).unwrap();
        let block_align = channels * 2;
        f.write_all(&block_align.to_le_bytes()).unwrap();
        f.write_all(&16u16.to_le_bytes()).unwrap();
        f.write_all(b"data").unwrap();
        f.write_all(&data_bytes.to_le_bytes()).unwrap();
        for i in 0..frames {
            let t = i as f32 / sample_rate as f32;
            let val = ((2.0 * std::f32::consts::PI * 440.0 * t).sin() * 12000.0) as i16;
            for _ in 0..channels {
                f.write_all(&val.to_le_bytes()).unwrap();
            }
        }
        f.flush().unwrap();
    }

    #[test]
    fn transcode_wav_to_320k_and_128k_mp3_and_respects_max_secs() {
        let dir = std::env::temp_dir().join(format!("scs_ios_audio_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let wav = dir.join("sine.wav");
        let full_mp3 = dir.join("full.mp3");
        let short_mp3 = dir.join("short.mp3");
        write_test_wav(&wav, 44_100, 2, 2.0);

        decode_with_symphonia_to_mp3(&wav, &full_mp3, "wav", 320, None, None, None).unwrap();
        decode_with_symphonia_to_mp3(&wav, &short_mp3, "wav", 128, Some(0.5), None, None).unwrap();

        let full_bytes = std::fs::read(&full_mp3).unwrap();
        let short_bytes = std::fs::read(&short_mp3).unwrap();
        assert!(full_bytes.len() > 20_000, "unexpected small 320k mp3: {}", full_bytes.len());
        assert!(short_bytes.len() > 2_000, "unexpected small 128k mp3: {}", short_bytes.len());
        assert!(short_bytes.len() * 3 < full_bytes.len());
        assert_eq!(full_bytes[0], 0xFF);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
