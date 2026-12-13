# 安卓独立使用选定的像素天线。传入 -AppOnly 时只读写 APP 内的图标资源，
# 默认全量导出时也分开读取母版，避免以后更新其他端的图标时覆盖安卓的选择。
param([switch]$AppOnly)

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
    $attributes = [System.Drawing.Imaging.ImageAttributes]::new()
    try {
        # SourceCopy 保留透明通道；高质量重采样仅负责尺寸转换，避免小图边缘出现锯齿。
        # 镜像延展原图边缘，避免双三次采样混入画布外的透明像素，在浅底上产生细方框。
        $attributes.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
        $graphics.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.DrawImage($Source, [System.Drawing.Rectangle]::new(0, 0, $Size, $Size), $Region.X, $Region.Y, $Region.Width, $Region.Height, [System.Drawing.GraphicsUnit]::Pixel, $attributes)
        $bitmap.Save($destination, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $attributes.Dispose()
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

if (-not $AppOnly) {
    $icon = [System.Drawing.Bitmap]::new((Join-Path $projectRoot 'assets/brand/icon.png'))
    try {
        $iconRegion = [System.Drawing.Rectangle]::new(0, 0, $icon.Width, $icon.Height)
        Export-BrandPng $icon $iconRegion 128 'assets/brand/icon-preview.png'
        Export-BrandPng $icon $iconRegion 48 'web/src/assets/favicon.png'
        Export-BrandPng $icon $iconRegion 128 'web/src/assets/brand-mark.png'
    } finally {
        $icon.Dispose()
    }

    # Windows EXE 和任务栏沿用原有母版与多尺寸导出流程。
    & (Join-Path $PSScriptRoot 'export-windows-icon.ps1')
}

# 使用用户选定的 B 版原图作为唯一来源。设计稿不加入 Flutter 的资源清单，
# APK 仅携带页面实际使用的缩略图与安卓系统按密度选择的桌面图标。
$icon = [System.Drawing.Bitmap]::new((Join-Path $projectRoot 'APP/design/logo/2026-12-14/icon-b.png'))
try {
    $iconRegion = [System.Drawing.Rectangle]::new(0, 0, $icon.Width, $icon.Height)
    # 最大显示尺寸为 48dp，按四倍屏幕密度导出，圆角交给 Flutter 组件处理。
    Export-BrandPng $icon $iconRegion 192 'APP/assets/brand/mark.png'

    # 安卓旧版启动器按密度选取位图；新版自适应图标复用同一图像和安全留白。
    foreach ($density in @{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }.GetEnumerator()) {
        Export-BrandPng $icon $iconRegion $density.Value "APP/android/app/src/main/res/mipmap-$($density.Key)/ic_launcher.png"
    }

    # 自适应图标沿用四边各 18% 的前景留白，给信号波纹与底座保留空间。
    # 留白由独立背景层填充，取母版四角的平均色，避免采样到天线主体的高光。
    # 每次导出同时更新背景资源，使后续更换母版时不会遗漏安卓桌面的外圈颜色。
    $corners = @(
        $icon.GetPixel(0, 0)
        $icon.GetPixel(($icon.Width - 1), 0)
        $icon.GetPixel(0, ($icon.Height - 1))
        $icon.GetPixel(($icon.Width - 1), ($icon.Height - 1))
    )
    $red = [int][Math]::Round(($corners.R | Measure-Object -Average).Average)
    $green = [int][Math]::Round(($corners.G | Measure-Object -Average).Average)
    $blue = [int][Math]::Round(($corners.B | Measure-Object -Average).Average)
    $background = '#{0:X2}{1:X2}{2:X2}' -f $red, $green, $blue
    $backgroundXml = @"
<resources>
    <!-- 自适应图标外圈使用安卓母版四角平均色，由 scripts/export-brand.ps1 -AppOnly 导出。 -->
    <color name="launcher_background">$background</color>
</resources>
"@
    Set-Content -LiteralPath (Join-Path $projectRoot 'APP/android/app/src/main/res/values/brand_colors.xml') -Value $backgroundXml -Encoding utf8NoBOM
} finally {
    $icon.Dispose()
}
