//! 穿过真正的 EXE 资源与 Windows Shell，防止界面已有 Logo、任务栏却仍取到默认图标。
#![cfg(windows)]

use codex_remote::platform::wide;
use std::ptr::null_mut;
use windows_sys::Win32::{
    Foundation::FreeLibrary,
    System::LibraryLoader::*,
    UI::{Shell::ExtractIconExW, WindowsAndMessaging::*},
};

#[test]
fn executable_embeds_all_brand_icon_sizes_for_windows_shell() {
    let exe = wide(env!("CARGO_BIN_EXE_codex-remote"));
    unsafe {
        assert_eq!(
            ExtractIconExW(exe.as_ptr(), -1, null_mut(), null_mut(), 0),
            1,
            "Windows Shell 无法从 EXE 提取品牌图标，任务栏和快捷方式会使用默认图标"
        );
        // 只把 EXE 作为资源文件读取，不执行程序、不创建窗口或连接真实桌面。
        let module = LoadLibraryExW(
            exe.as_ptr(),
            null_mut(),
            LOAD_LIBRARY_AS_DATAFILE | LOAD_LIBRARY_AS_IMAGE_RESOURCE,
        );
        assert!(!module.is_null());
        let resource = FindResourceW(module, 1usize as *const u16, 14usize as *const u16);
        assert!(!resource.is_null());
        let size = SizeofResource(module, resource) as usize;
        let loaded = LoadResource(module, resource);
        let bytes = std::slice::from_raw_parts(LockResource(loaded).cast::<u8>(), size);
        let count = u16::from_le_bytes(bytes[4..6].try_into().unwrap()) as usize;
        let expected = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256];
        assert_eq!(count, expected.len());
        let mut sizes = Vec::new();
        for entry in bytes[6..].chunks_exact(14).take(count) {
            sizes.push(if entry[0] == 0 { 256 } else { entry[0] as u16 });
        }
        sizes.sort_unstable();
        FreeLibrary(module);
        assert_eq!(sizes, expected, "EXE 中缺少原生 DPI 图标尺寸");
        // 正常提取也必须得到真实的大、小图标句柄，不只存在空的资源目录。
        let mut big = null_mut();
        let mut small = null_mut();
        assert!(ExtractIconExW(exe.as_ptr(), 0, &mut big, &mut small, 1) > 0);
        assert!(!big.is_null() && !small.is_null());
        DestroyIcon(big);
        DestroyIcon(small);
    }
}
