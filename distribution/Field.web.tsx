import { useEffect, useRef } from 'react'

// One canvas pixel becomes a three-pixel square. Ordered dithering keeps the
// grain in place while the underlying contours drift.
export function Field() {
  const ref = useRef<HTMLCanvasElement>(null)
  useEffect(() => {
    const canvas = ref.current
    const ctx = canvas?.getContext('2d')
    if (!canvas || !ctx) return
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)')
    const threshold = [0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5]
    let timer = 0
    function paint() {
      const w = canvas!.width, h = canvas!.height
      const t = reduced.matches ? 0 : performance.now() / 19000
      const image = ctx!.createImageData(w,h)
      for (let y=0; y<h; y++) {
        const v = y / 19
        const bend = Math.sin(v * 1.2 - t) * .77
        for (let x=0; x<w; x++) {
          const u = x / 22
          const density = .65 + .38*Math.sin(u + bend + t) + .27*Math.cos(v - u * .69 + t)
            + .24*Math.cos(2.3*u + v + bend) + .1*Math.sin(v*3 - u - t)
          if (density*16 > threshold[(y%4)*4 + x%4]! + .5) image.data[(w*y+x)*4+3] = 255
        }
      }
      ctx!.putImageData(image,0,0)
    }
    function resize() {
      canvas!.width = Math.ceil(window.innerWidth/3)
      canvas!.height = Math.ceil(window.innerHeight/3)
      window.clearInterval(timer)
      if (document.hidden) return
      paint()
      if (!reduced.matches) timer = window.setInterval(paint, 260)
    }
    resize()
    window.addEventListener('resize',resize)
    reduced.addEventListener('change',resize)
    document.addEventListener('visibilitychange',resize)
    return () => {
      window.clearInterval(timer)
      window.removeEventListener('resize',resize)
      reduced.removeEventListener('change',resize)
      document.removeEventListener('visibilitychange',resize)
    }
  }, [])
  return <canvas aria-hidden="true" ref={ref} />
}
