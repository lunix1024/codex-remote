# 用户确认的母版保存在 assets/brand；此脚本只导出不同使用尺寸，
# 保留冰川蓝浅底、青蓝与靛蓝连接环，确保网页和安卓使用同一张原图。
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

$icon = [System.Drawing.Bitmap]::new((Join-Path $projectRoot 'assets/brand/icon.png'))
try {
    $iconRegion = [System.Drawing.Rectangle]::new(0, 0, $icon.Width, $icon.Height)
    Export-BrandPng $icon $iconRegion 128 'assets/brand/icon-preview.png'
    Export-BrandPng $icon $iconRegion 48 'web/src/assets/favicon.png'

    # 界面保留冰川蓝母版的底色与玻璃光泽，不裁切，也不随深浅色主题重新着色。
    Export-BrandPng $icon $iconRegion 128 'web/src/assets/brand-mark.png'
    $appAssetDirectory = Join-Path $projectRoot 'APP/assets/brand'
    [void][System.IO.Directory]::CreateDirectory($appAssetDirectory)
    Copy-Item -LiteralPath (Join-Path $projectRoot 'web/src/assets/brand-mark.png') -Destination (Join-Path $appAssetDirectory 'mark.png')

    # 安卓旧版启动器按密度选取位图；新版自适应图标复用同一图像和安全留白。
    foreach ($density in @{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }.GetEnumerator()) {
        Export-BrandPng $icon $iconRegion $density.Value "APP/android/app/src/main/res/mipmap-$($density.Key)/ic_launcher.png"
    }

    # 自适应图标沿用四边各 18% 的前景留白，系统放大裁切后仍能完整显示连接环。
    # 留白由独立背景层填充；取母版四角的平均色，避免沿用旧绿色或取到主体高光。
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
    <!-- 自适应图标外圈使用母版四角平均色，由 scripts/export-brand.ps1 同步导出。 -->
    <color name="launcher_background">$background</color>
</resources>
"@
    Set-Content -LiteralPath (Join-Path $projectRoot 'APP/android/app/src/main/res/values/brand_colors.xml') -Value $backgroundXml -Encoding utf8NoBOM
} finally {
    $icon.Dispose()
}

# Windows EXE 和任务栏共用同一母版，并为不同屏幕缩放保留原生尺寸。
& (Join-Path $PSScriptRoot 'export-windows-icon.ps1')
