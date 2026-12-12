//! Per-pixel text surface, with an almost transparent background hit region.
use crate::taskbar::{Placement, Reading, Rect, Tone, CHART_WIDTH};
use std::{
    mem::{size_of, zeroed},
    ptr::{null, null_mut},
};
use windows_sys::Win32::{
    Foundation::{HWND, POINT, RECT, SIZE},
    Graphics::Gdi::*,
    UI::WindowsAndMessaging::{UpdateLayeredWindow, ULW_ALPHA},
};

fn wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain(Some(0)).collect()
}
unsafe fn font(dpi: u32) -> HFONT {
    CreateFontW(
        -((9 * dpi / 72) as i32).max(10),
        0,
        0,
        0,
        FW_NORMAL as i32,
        0,
        0,
        0,
        DEFAULT_CHARSET as u32,
        0,
        0,
        ANTIALIASED_QUALITY as u32,
        0,
        wide("微软雅黑").as_ptr(),
    )
}
fn writing_color(tone: Tone, light: bool) -> [u8; 3] {
    // Colors use DIB byte order (blue, green, red).
    match (tone, light) {
        (Tone::Neutral, true) => [0, 0, 0],
        (Tone::Neutral, false) => [255, 255, 255],
        (Tone::Active, true) => [54, 105, 10],
        (Tone::Active, false) => [150, 220, 105],
        (Tone::Slow, true) => [42, 31, 180],
        (Tone::Slow, false) => [135, 126, 255],
    }
}

fn premultiplied(color: [u8; 3], alpha: u8) -> [u8; 4] {
    let [blue, green, red] =
        color.map(|channel| ((u16::from(channel) * u16::from(alpha) + 127) / 255) as u8);
    [blue, green, red, alpha]
}

fn text_alpha(pixels: &mut [u8], light: bool) {
    for pixel in pixels.chunks_exact_mut(4) {
        let coverage = pixel[0].max(pixel[1]).max(pixel[2]);
        let tone = if pixel[0] > 0 {
            Tone::Neutral
        } else if pixel[1] > 0 {
            Tone::Active
        } else if pixel[2] > 0 {
            Tone::Slow
        } else {
            Tone::Neutral
        };
        // A nonzero alpha preserves the rectangular mouse target between glyphs.
        pixel.copy_from_slice(&premultiplied(writing_color(tone, light), coverage.max(1)));
    }
}

fn sparkline(
    pixels: &mut [u8],
    width: i32,
    height: i32,
    area: Rect,
    rates: &[f64],
    color: [u8; 3],
) {
    if rates.is_empty() || area.width() <= 0 || area.height() <= 0 {
        return;
    }
    let color = premultiplied(color, 220);
    let put = |pixels: &mut [u8], x: i32, y: i32| {
        if x >= 0 && x < width && y >= 0 && y < height {
            let offset = ((y * width + x) * 4) as usize;
            pixels[offset..offset + 4].copy_from_slice(&color);
        }
    };
    let mut previous: Option<(i32, i32)> = None;
    let last = rates.len().saturating_sub(1);
    for (index, rate) in rates.iter().enumerate() {
        let x = if last == 0 {
            (area.left + area.right) / 2
        } else {
            area.left + index as i32 * (area.width() - 1) / last as i32
        };
        let y =
            area.bottom - 1 - (rate.clamp(0.0, 1.0) * f64::from(area.height() - 1)).round() as i32;
        if let Some((mut prev_x, mut prev_y)) = previous {
            let dx = (x - prev_x).abs();
            let dy = -(y - prev_y).abs();
            let step_x = (x - prev_x).signum();
            let step_y = (y - prev_y).signum();
            let mut error = dx + dy;
            while (prev_x, prev_y) != (x, y) {
                put(pixels, prev_x, prev_y);
                let twice = 2 * error;
                if twice >= dy {
                    error += dy;
                    prev_x += step_x;
                }
                if twice <= dx {
                    error += dx;
                    prev_y += step_y;
                }
            }
        }
        put(pixels, x, y);
        previous = Some((x, y));
    }
}

struct Surface {
    dc: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
    bits: *mut u8,
    length: usize,
}
impl Surface {
    unsafe fn new(width: i32, height: i32) -> Option<Self> {
        if width <= 0 || height <= 0 || width > 8192 || height > 2048 {
            return None;
        }
        let dc = CreateCompatibleDC(null_mut());
        if dc.is_null() {
            return None;
        }
        let mut info: BITMAPINFO = zeroed();
        info.bmiHeader = BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width,
            biHeight: -height,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..zeroed()
        };
        let mut bits = null_mut();
        let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        if bitmap.is_null() || bits.is_null() {
            if !bitmap.is_null() {
                DeleteObject(bitmap);
            }
            DeleteDC(dc);
            return None;
        }
        let previous = SelectObject(dc, bitmap);
        let length = width as usize * height as usize * 4;
        std::ptr::write_bytes(bits.cast::<u8>(), 0, length);
        Some(Self {
            dc,
            bitmap,
            previous,
            bits: bits.cast(),
            length,
        })
    }
}
impl Drop for Surface {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.previous);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}
pub unsafe fn render(hwnd: HWND, readings: &[Reading], placement: Placement, light: bool) -> bool {
    let area = placement.area;
    let Some(surface) = Surface::new(area.width(), area.height()) else {
        return false;
    };
    let font = font(placement.dpi);
    let previous = SelectObject(surface.dc, font);
    SetBkMode(surface.dc, TRANSPARENT as i32);
    let px = |n: i32| ((n as i64 * placement.dpi as i64) / 96) as i32;
    for (index, reading) in readings.iter().enumerate() {
        let column = placement.column(index);
        let line_height = px(16).min(column.height() / reading.lines.len().max(1) as i32);
        let top = column.top + (column.height() - line_height * reading.lines.len() as i32) / 2;
        let text_right = column.right - px(4) - if placement.chart { px(CHART_WIDTH) } else { 0 };
        for (line_index, line) in reading.lines.iter().enumerate() {
            let mut rect = RECT {
                left: column.left + px(4),
                right: text_right,
                top: top + line_height * line_index as i32,
                bottom: top + line_height * (line_index as i32 + 1),
            };
            // The alpha pass recolors these three mutually exclusive glyph masks.
            SetTextColor(
                surface.dc,
                match line.tone {
                    Tone::Neutral => 0x00ffffff,
                    Tone::Active => 0x0000ff00,
                    Tone::Slow => 0x000000ff,
                },
            );
            DrawTextW(
                surface.dc,
                wide(if placement.compact {
                    &line.compact
                } else {
                    &line.text
                })
                .as_ptr(),
                -1,
                &mut rect,
                DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS,
            );
        }
    }
    SelectObject(surface.dc, previous);
    DeleteObject(font);
    GdiFlush();
    let pixels = std::slice::from_raw_parts_mut(surface.bits, surface.length);
    text_alpha(pixels, light);
    if placement.chart {
        for (index, reading) in readings.iter().enumerate() {
            let column = placement.column(index);
            let chart = Rect {
                left: column.right - px(CHART_WIDTH - 2),
                right: column.right - px(8),
                top: column.top + px(6),
                bottom: column.bottom - px(6),
            };
            sparkline(
                pixels,
                area.width(),
                area.height(),
                chart,
                &reading.trend,
                writing_color(reading.trend_tone, light),
            );
        }
    }
    let size = SIZE {
        cx: area.width(),
        cy: area.height(),
    };
    let origin = POINT { x: 0, y: 0 };
    let blend = BLENDFUNCTION {
        BlendOp: AC_SRC_OVER as u8,
        BlendFlags: 0,
        SourceConstantAlpha: 255,
        AlphaFormat: AC_SRC_ALPHA as u8,
    };
    UpdateLayeredWindow(
        hwnd,
        null_mut(),
        null(),
        &size,
        surface.dc,
        &origin,
        0,
        &blend,
        ULW_ALPHA,
    ) != 0
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn transparent_background_keeps_hit_target_and_text_has_premultiplied_alpha() {
        let source = [0, 0, 0, 0, 128, 128, 128, 0, 255, 255, 255, 0];
        let mut light = source;
        text_alpha(&mut light, true);
        assert_eq!(light, [0, 0, 0, 1, 0, 0, 0, 128, 0, 0, 0, 255]);
        let mut dark = source;
        text_alpha(&mut dark, false);
        assert_eq!(dark, [1, 1, 1, 1, 128, 128, 128, 128, 255, 255, 255, 255]);
    }

    #[test]
    fn tint_and_trend_preserve_the_text_alpha_and_open_hit_area() {
        let mut pixels = [0; 5 * 3 * 4];
        pixels[..8].copy_from_slice(&[0, 0, 128, 0, 0, 128, 0, 0]);
        text_alpha(&mut pixels, false);
        let slow = premultiplied(writing_color(Tone::Slow, false), 128);
        let active = premultiplied(writing_color(Tone::Active, false), 128);
        assert_eq!(&pixels[..8], &[slow, active].concat());

        let area = Rect {
            left: 2,
            top: 0,
            right: 5,
            bottom: 3,
        };
        let color = writing_color(Tone::Slow, false);
        sparkline(&mut pixels, 5, 3, area, &[0.0, 1.0], color);
        assert_eq!(&pixels[..8], &[slow, active].concat());
        assert_eq!(&pixels[8..12], &[1, 1, 1, 1]);
        assert_eq!(&pixels[16..20], &premultiplied(color, 220));
        assert_eq!(&pixels[32..36], &premultiplied(color, 220));
        assert_eq!(&pixels[48..52], &premultiplied(color, 220));
    }
}
