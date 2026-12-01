# 用户确认的母版保存在 assets/brand；此脚本只导出不同使用尺寸，
# 保留绿色背景、白色括号与箭头，确保网页和安卓使用同一张原图。
[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$projectRoot = Split-Path $PSScriptRoot -Parent

function Export-BrandPng {
    param([System.Drawing.Image]$Source, [System.Drawing.Rectangle]$Region, [int]$Size, [string]$RelativePath)
    $destination = Join-Path $projectRoot $RelativePath
    [void][System.IO.Directory]::CreateDirectory((Split-Path $destination -Parent))
    $bitmap = [System.Drawing.Bitmap]::new($Size, $Size)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        # SourceCopy 保留透明通道；高质量重采样仅负责尺寸转换，避免小图边缘出现锯齿。
        $graphics.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.DrawImage($Source, [System.Drawing.Rectangle]::new(0, 0, $Size, $Size), $Region, [System.Drawing.GraphicsUnit]::Pixel)
        $bitmap.Save($destination, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

$icon = [System.Drawing.Bitmap]::new((Join-Path $projectRoot 'assets/brand/icon.png'))
try {
    $iconRegion = [System.Drawing.Rectangle]::new(0, 0, $icon.Width, $icon.Height)
    Export-BrandPng $icon $iconRegion 128 'assets/brand/icon-preview.png'
    Export-BrandPng $icon $iconRegion 48 'web/src/assets/favicon.png'

    # 界面直接使用绿色底图，不再裁切或给深色模式单独着色，避免改变用户选定的样式。
    Export-BrandPng $icon $iconRegion 128 'web/src/assets/brand-mark.png'
    $appAssetDirectory = Join-Path $projectRoot 'APP/assets/brand'
    [void][System.IO.Directory]::CreateDirectory($appAssetDirectory)
    Copy-Item -LiteralPath (Join-Path $projectRoot 'web/src/assets/brand-mark.png') -Destination (Join-Path $appAssetDirectory 'mark.png')

    # 安卓旧版启动器按密度选取位图；新版自适应图标复用同一图像和安全留白。
    foreach ($density in @{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }.GetEnumerator()) {
        Export-BrandPng $icon $iconRegion $density.Value "APP/android/app/src/main/res/mipmap-$($density.Key)/ic_launcher.png"
    }
} finally {
    $icon.Dispose()
}
