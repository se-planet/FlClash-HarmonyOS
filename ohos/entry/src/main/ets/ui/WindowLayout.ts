export const dockHeight: number = 62

export function dockMargin(shortWindow: boolean): number {
  return shortWindow ? 6 : 9
}

export function dockClearance(shortWindow: boolean): number {
  return dockHeight + dockMargin(shortWindow) + 8
}

export class DockFrame {
  width: number = 0
  x: number = 0
}

export function dockFrame(viewport: number, count: number, position: number): DockFrame {
  const frame = new DockFrame()
  const inset = Math.max(0, Math.min(14, (viewport - count * 54) / 2))
  const available = Math.max(0, viewport - inset * 2)
  const manual = position === 1 || position === 2
  const ideal = position === 0 ? count * 84 : Math.max(count * 54, Math.min(count * 68, available - 44))
  frame.width = Math.min(available, ideal)
  if (manual) frame.x = ((available - frame.width) / 2) * (position === 1 ? -1 : 1)
  return frame
}

export class WindowLayout {
  compact: boolean = false
  split: boolean = false
  columns: number = 1
}

export function frameFor(width: number, type: string): WindowLayout {
  const frame = new WindowLayout()
  frame.split = width >= (type === 'tablet' ? 640 : 656)
  frame.compact = frame.split && width < 720
  frame.columns = width >= 1060 ? 4 : width >= 780 ? 3 : width >= 528 ? 2 : 1
  return frame
}
