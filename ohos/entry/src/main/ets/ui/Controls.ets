const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const tint: Resource = $r('app.color.tint')

@Builder
export function glyph(icon: Resource, color: ResourceColor = accent, size: number = 20) {
  SymbolGlyph(icon).fontSize(size).fontColor([color]).accessibilityLevel('no')
}

@Builder
export function caption(label: () => string) {
  Text(label()).fontSize(14).fontColor(muted).width('100%').padding({ left: 4, right: 4 })
}

@Builder
export function entryButton(label: string, tap: () => void, filled: boolean = false, available: () => boolean = () => true) {
  Button(label).fontSize(16).fontWeight(FontWeight.Medium).fontColor(filled ? Color.White : accent)
    .backgroundColor(filled ? $r('app.color.primary') : tint).width('100%').constraintSize({ minHeight: 50 })
    .enabled(available()).onClick(tap)
}

@Builder
export function overflowGlyph(color: ResourceColor) {
  Row({ space: 4 }) {
    Circle().width(4).height(4).fill(color)
    Circle().width(4).height(4).fill(color)
    Circle().width(4).height(4).fill(color)
  }.accessibilityLevel('no')
}
