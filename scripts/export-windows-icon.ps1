# 从现有品牌母版导出 Windows 多尺寸 ICO，只转换尺寸和封装格式，不重绘或修改配色。
[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$iconProjectRoot = Split-Path $PSScriptRoot -Parent
$iconSource = [System.Drawing.Bitmap]::new((Join-Path $iconProjectRoot 'APP/design/logo/2026-12-14/icon-b.png'))
$iconSizes = @(16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
$iconFrames = [System.Collections.Generic.List[byte[]]]::new()
try {
    foreach ($iconSize in $iconSizes) {
        $iconBitmap = [System.Drawing.Bitmap]::new($iconSize, $iconSize)
        $iconGraphics = [System.Drawing.Graphics]::FromImage($iconBitmap)
        $iconAttributes = [System.Drawing.Imaging.ImageAttributes]::new()
        $iconFrame = [System.IO.MemoryStream]::new()
        try {
            # 镜像延展边界，避免采样到母版之外的透明像素；每档直接从母版缩放，避免逐级模糊。
            $iconAttributes.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
            $iconGraphics.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
            $iconGraphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $iconGraphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $iconGraphics.DrawImage($iconSource, [System.Drawing.Rectangle]::new(0, 0, $iconSize, $iconSize), 0, 0, $iconSource.Width, $iconSource.Height, [System.Drawing.GraphicsUnit]::Pixel, $iconAttributes)
            $iconBitmap.Save($iconFrame, [System.Drawing.Imaging.ImageFormat]::Png)
            $iconFrames.Add($iconFrame.ToArray())
        } finally {
            $iconFrame.Dispose()
            $iconAttributes.Dispose()
            $iconGraphics.Dispose()
            $iconBitmap.Dispose()
        }
    }
    $iconPath = Join-Path $iconProjectRoot 'assets/brand/windows.ico'
    $iconStream = [System.IO.File]::Create($iconPath)
    $iconWriter = [System.IO.BinaryWriter]::new($iconStream)
    try {
        # ICONDIR + ICONDIRENTRY 使用小端整数；256 像素按 ICO 规范在宽高字段中编码为 0。
        $iconWriter.Write([uint16]0)
        $iconWriter.Write([uint16]1)
        $iconWriter.Write([uint16]$iconSizes.Count)
        $iconOffset = 6 + 16 * $iconSizes.Count
        for ($iconIndex = 0; $iconIndex -lt $iconSizes.Count; $iconIndex++) {
            $iconDimension = if ($iconSizes[$iconIndex] -eq 256) { 0 } else { $iconSizes[$iconIndex] }
            $iconWriter.Write([byte]$iconDimension)
            $iconWriter.Write([byte]$iconDimension)
            $iconWriter.Write([byte]0)
            $iconWriter.Write([byte]0)
            $iconWriter.Write([uint16]1)
            $iconWriter.Write([uint16]32)
            $iconWriter.Write([uint32]$iconFrames[$iconIndex].Length)
            $iconWriter.Write([uint32]$iconOffset)
            $iconOffset += $iconFrames[$iconIndex].Length
        }
        foreach ($iconFrame in $iconFrames) { $iconWriter.Write($iconFrame) }
    } finally {
        $iconWriter.Dispose()
        $iconStream.Dispose()
    }
    Write-Output 'Windows 多尺寸图标已导出：16–256 像素，共 10 档。'
} finally {
    $iconSource.Dispose()
}
