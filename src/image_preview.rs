//! 图片预览只生成派生字节，不覆盖原图。小文件原样返回，大图由主机压缩后再传给手机。
use crate::{
    attachments::Attachment,
    error::{AppError, Result},
};
use image::{
    codecs::jpeg::JpegEncoder, DynamicImage, ImageDecoder, ImageReader, Limits, Rgb, RgbImage,
};
use std::io::Cursor;
use tokio::sync::Semaphore;

pub const ORIGINAL_THRESHOLD: usize = 500 * 1024;
const MAX_EDGE: u32 = 1600;
static PREVIEW_SLOTS: Semaphore = Semaphore::const_new(2);

pub struct ImagePreview {
    pub attachment: Attachment,
    pub original_bytes: usize,
    pub compressed: bool,
}

/// CPU 编解码进入阻塞线程，独立限额避免多张图片同时解码拖慢实时回复与审批。
pub async fn prepare(attachment: Attachment) -> Result<ImagePreview> {
    if attachment.bytes.len() <= ORIGINAL_THRESHOLD
        || !attachment.content_type.starts_with("image/")
    {
        return Ok(ImagePreview {
            original_bytes: attachment.bytes.len(),
            attachment,
            compressed: false,
        });
    }
    let permit = PREVIEW_SLOTS.acquire().await.map_err(|_| preview_error())?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        compress(attachment)
    })
    .await
    .map_err(|_| preview_error())?
}

fn preview_error() -> AppError {
    AppError::new(422, "暂时无法生成压缩预览，可以选择查看原图。")
}

fn compress(attachment: Attachment) -> Result<ImagePreview> {
    let original_bytes = attachment.bytes.len();
    let mut reader = ImageReader::new(Cursor::new(&attachment.bytes))
        .with_guessed_format()
        .map_err(|_| preview_error())?;
    let mut limits = Limits::default();
    limits.max_alloc = Some(128 * 1024 * 1024);
    limits.max_image_width = Some(32768);
    limits.max_image_height = Some(32768);
    reader.limits(limits);
    let mut decoder = reader.into_decoder().map_err(|_| preview_error())?;
    let orientation = decoder.orientation().map_err(|_| preview_error())?;
    let mut decoded = DynamicImage::from_decoder(decoder).map_err(|_| preview_error())?;
    decoded.apply_orientation(orientation);
    let thumb = decoded
        .thumbnail(
            MAX_EDGE.min(decoded.width()),
            MAX_EDGE.min(decoded.height()),
        )
        .to_rgba8();
    // JPEG 预览用白底表现透明像素；查看原图时仍返回原始格式、透明度和动画。
    let rgb = RgbImage::from_fn(thumb.width(), thumb.height(), |x, y| {
        let pixel = thumb.get_pixel(x, y).0;
        let alpha = u32::from(pixel[3]);
        Rgb([0, 1, 2]
            .map(|i| ((u32::from(pixel[i]) * alpha + 255 * (255 - alpha) + 127) / 255) as u8))
    });
    let mut image = DynamicImage::ImageRgb8(rgb);
    let mut bytes = jpeg(&image, 80)?;
    while bytes.len() > ORIGINAL_THRESHOLD && (image.width() > 320 || image.height() > 320) {
        image = image.thumbnail(
            (image.width() * 3 / 4).max(1),
            (image.height() * 3 / 4).max(1),
        );
        bytes = jpeg(&image, 70)?;
    }
    Ok(ImagePreview {
        attachment: Attachment {
            bytes,
            content_type: "image/jpeg",
        },
        original_bytes,
        compressed: true,
    })
}

fn jpeg(image: &DynamicImage, quality: u8) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    JpegEncoder::new_with_quality(&mut bytes, quality)
        .encode_image(image)
        .map_err(|_| preview_error())?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{ImageFormat, Rgba, RgbaImage};

    #[tokio::test]
    async fn threshold_is_inclusive_and_text_is_never_compressed() {
        for length in [ORIGINAL_THRESHOLD - 1, ORIGINAL_THRESHOLD] {
            let bytes = vec![1; length];
            let result = prepare(Attachment {
                bytes: bytes.clone(),
                content_type: "image/png",
            })
            .await
            .unwrap();
            assert!(!result.compressed);
            assert_eq!(result.attachment.bytes, bytes);
        }
        let text = vec![b'a'; ORIGINAL_THRESHOLD + 1];
        let result = prepare(Attachment {
            bytes: text.clone(),
            content_type: "text/plain; charset=utf-8",
        })
        .await
        .unwrap();
        assert!(!result.compressed);
        assert_eq!(result.attachment.bytes, text);
    }

    #[tokio::test]
    async fn large_image_becomes_decodable_preview_without_modifying_original() {
        let image = RgbaImage::from_fn(1800, 1200, |x, y| {
            let n = x
                .wrapping_mul(1664525)
                .wrapping_add(y.wrapping_mul(1013904223));
            Rgba([(n >> 16) as u8, (n >> 8) as u8, n as u8, 255])
        });
        let mut output = Cursor::new(Vec::new());
        DynamicImage::ImageRgba8(image)
            .write_to(&mut output, ImageFormat::Png)
            .unwrap();
        let original = output.into_inner();
        assert!(original.len() > ORIGINAL_THRESHOLD);
        let result = prepare(Attachment {
            bytes: original.clone(),
            content_type: "image/png",
        })
        .await
        .unwrap();
        assert!(result.compressed);
        assert_eq!(result.original_bytes, original.len());
        assert_eq!(result.attachment.content_type, "image/jpeg");
        assert!(result.attachment.bytes.len() < original.len());
        assert!(result.attachment.bytes.len() <= ORIGINAL_THRESHOLD);
        let decoded = image::load_from_memory(&result.attachment.bytes).unwrap();
        assert!(decoded.width() <= MAX_EDGE && decoded.height() <= MAX_EDGE);
        assert!(image::load_from_memory(&original).is_ok());
    }

    #[tokio::test]
    async fn invalid_large_image_reports_preview_error_instead_of_sending_original() {
        assert_eq!(
            prepare(Attachment {
                bytes: vec![0; ORIGINAL_THRESHOLD + 1],
                content_type: "image/png"
            })
            .await
            .err()
            .unwrap()
            .status,
            422
        );
    }
}
