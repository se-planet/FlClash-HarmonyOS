// All values here are window-local physical pixels. Window metrics, unlike vp,
// share units with the live crease and the system's avoid areas.
export class Box {
  left: number = 0
  top: number = 0
  width: number = 0
  height: number = 0
}

export class Panes {
  left: number = 0
  right: number = 0
  top: number = 0
  bottom: number = 0
  summary: Box = new Box()
  route: Box = new Box()
  dialogWidth: number = 0
  dialogOnTop: boolean = false
}

export function bent(status: number): boolean {
  // Display.FoldStatus includes both hinges in the numeric value on triple folds.
  return status === 3 || status === 13 || status === 21 || status === 22 || status === 23
}

class Span {
  start: number = 0
  end: number = 0
}

function span(start: number, end: number): Span {
  return { start, end }
}

// A flat panel also reports its physical crease. Split only in a bent posture,
// and only where the live crease intersects the full usable cross-axis.
export function placeFold(windowRect: Box, safe: Panes, density: number, status: number, creases: Box[],
  screenWidth: number = 0, screenHeight: number = 0): Panes {
  if (!bent(status) || !Number.isFinite(density) || density <= 0 || !creases.length) return safe
  const width = windowRect.width - safe.left - safe.right
  const height = windowRect.height - safe.top - safe.bottom
  if (width <= 0 || height <= 0) return safe
  const x = windowRect.left + safe.left
  const y = windowRect.top + safe.top
  const vertical = creases[0].height > creases[0].width
  const limit = vertical ? width : height
  const gap = Math.ceil(4 * density)
  const blocked: Span[] = []
  for (const rect of creases) {
    if (rect.width < 0 || rect.height < 0) continue
    // A rotated wide fold may report a nonzero origin on a full-length
    // crease, even when the display itself starts at (0, 0). Its span
    // across the entire display is definitive only on the long axis.
    const across = vertical ? (rect.height === screenHeight && screenHeight > 0 ? 0 : rect.top) :
      (rect.width === screenWidth && screenWidth > 0 ? 0 : rect.left)
    if (vertical ? across > y || across + rect.height < y + height :
      across > x || across + rect.width < x + width) continue
    const start = vertical ? rect.left - x : rect.top - y
    const end = start + (vertical ? rect.width : rect.height)
    // A floating window can start or end inside the bend. Reserve the
    // intersection even if only one clear portion of the window remains.
    if (end <= 0 || start >= limit) continue
    blocked.push(span(Math.max(0, start - gap), Math.min(limit, end + gap)))
  }
  if (!blocked.length) return safe
  blocked.sort((a: Span, b: Span) => a.start - b.start)
  const clear: Span[] = []
  let cursor = 0
  for (const item of blocked) {
    if (item.start > cursor) clear.push(span(cursor, item.start))
    cursor = Math.max(cursor, item.end)
  }
  if (limit > cursor) clear.push(span(cursor, limit))
  // Prefer the lower pane on a desk. A narrow outside strip must never become
  // the only interactive area. With two hinges keep each view in one interval.
  const min = (vertical ? 276 : 248) * density
  const eligible = clear.filter((part: Span) => part.end - part.start >= min)
  if (!eligible.length) return safe
  const main = eligible[eligible.length - 1]
  const others = clear.filter((part: Span) => part !== main)
  others.sort((a: Span, b: Span) => (b.end - b.start) - (a.end - a.start))
  const panes = new Panes()
  panes.left = safe.left + (vertical ? main.start : 0)
  panes.right = safe.right + (vertical ? width - main.end : 0)
  panes.top = safe.top + (vertical ? 0 : main.start)
  panes.bottom = safe.bottom + (vertical ? 0 : height - main.end)
  // Overlay widgets are positioned relative to the window, outside Navigation.
  // Constrain them to the same interactive surface as the initiating button.
  panes.dialogOnTop = !vertical && main.start + main.end < limit
  panes.dialogWidth = vertical ? Math.min(400 * density, main.end - main.start - 24 * density) : 0
  for (let i = 0; i < Math.min(others.length, 2); i++) {
    const side = others[i]
    const panel = new Box()
    panel.left = safe.left + (vertical ? side.start : 0)
    panel.top = safe.top + (vertical ? 0 : side.start)
    panel.width = vertical ? side.end - side.start : width
    panel.height = vertical ? height : side.end - side.start
    if (panel.width < 200 * density || panel.height < 172 * density) continue
    if (i === 0) panes.summary = panel
    else panes.route = panel
  }
  return panes
}
