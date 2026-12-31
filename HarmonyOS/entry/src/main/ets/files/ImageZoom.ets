// 使用固定视口的局部坐标，缩放后的图片自身不能作为下一帧触点的坐标系。
export interface ImagePoint {
  id: number
  x: number
  y: number
}

export class ImageZoom {
  scale: number = 1
  x: number = 0
  y: number = 0
  private width: number = 0
  private height: number = 0
  private ratio: number = 0
  private first: number = -1
  private second: number = -1
  private lastX: number = 0
  private lastY: number = 0
  private distance: number = 0
  private points: Map<number, ImagePoint> = new Map<number, ImagePoint>()

  // 原图与压缩图共用同一视口，切图时可能没有新的尺寸回调，只重置图片和手势。
  reset(): void {
    this.end()
    this.scale = 1
    this.x = 0
    this.y = 0
    this.ratio = 0
  }

  resize(width: number, height: number): void {
    if (!(width > 0 && height > 0) || (this.width === width && this.height === height)) return
    this.width = width
    this.height = height
    this.end()
    this.move(this.x, this.y)
  }

  image(width: number, height: number): void {
    if (!(width > 0 && height > 0)) return
    this.ratio = width / height
    this.move(this.x, this.y)
  }

  // 只允许拖动实际超出可视区的部分。横图上下、长截图左右的留白不属于图片。
  private move(x: number, y: number): void {
    if (!this.ratio) return
    const w = Math.min(this.width, this.height * this.ratio)
    const h = Math.min(this.height, this.width / this.ratio)
    const dx = Math.max(0, (w * this.scale - this.width) / 2)
    const dy = Math.max(0, (h * this.scale - this.height) / 2)
    this.x = dx > 0 ? Math.max(-dx, Math.min(dx, x)) : 0
    this.y = dy > 0 ? Math.max(-dy, Math.min(dy, y)) : 0
  }

  end(): void {
    this.points.clear()
    this.clearReference()
  }

  private clearReference(): void {
    this.first = -1
    this.second = -1
    this.distance = 0
  }

  doubleTap(x: number, y: number): void {
    this.end()
    if (!this.ratio) return
    this.scale = this.scale > 1 ? 1 : 2.5
    this.move((x - this.width / 2) * (1 - this.scale), (y - this.height / 2) * (1 - this.scale))
  }

  // 某些系统只提供当前变化的手指的有效局部坐标，touches 中另一根手指会是 (0, 0)。
  // 逐个合并 changedTouches，未动的手指保留上次位置。抬指时只移除对应编号。
  update(changed: ImagePoint[], released: boolean = false): void {
    const closingPinch = released && this.points.size === 2
    for (const p of changed) {
      if (released) this.points.delete(p.id)
      else this.points.set(p.id, { id: p.id, x: p.x, y: p.y })
    }
    // 抬起第一根手指时，最后几帧移动可能已被系统合并。只在松手且接近适屏时
    // 消除微小残余缩放，避免连续捏合过程中画面突然跳回中心。
    if (closingPinch && this.points.size < 2 && this.scale < 1.06) {
      this.scale = 1
      this.x = 0
      this.y = 0
    }
    const points = Array.from(this.points.values())
    if (!this.ratio || !this.width || !this.height || points.length < 1 || points.length > 2) {
      this.clearReference()
      return
    }
    const a = points[0]
    const b = points.length === 2 ? points[1] : a
    const first = Math.min(a.id, b.id)
    const second = Math.max(a.id, b.id)
    const x = (a.x + b.x - this.width) / 2
    const y = (a.y + b.y - this.height) / 2
    const distance = Math.hypot(a.x - b.x, a.y - b.y)
    // 增减手指或更换触点时只建立新基准，不能把两指中点到剩余手指的距离当成拖动。
    // 同一对手指的回调顺序可能颠倒，按编号比较，绝不保存框架可能复用的触点对象。
    if (first === this.first && second === this.second) {
      const old = this.scale
      if (distance >= 1 && this.distance >= 1) {
        const next = old * distance / this.distance
        this.scale = next < 1.000001 ? 1 : Math.min(6, next)
      }
      // 让上一帧两指中点下的像素跟随当前中点。按实际生效的倍率计算，
      // 到达上下限时仍能平移，松开一指后自然过渡为单指拖动。
      const factor = this.scale / old
      this.move(x - (this.lastX - this.x) * factor, y - (this.lastY - this.y) * factor)
    }
    this.first = first
    this.second = second
    this.lastX = x
    this.lastY = y
    this.distance = distance
  }
}
