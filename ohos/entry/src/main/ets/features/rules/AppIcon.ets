import { AppRow } from '../../domain/AppCatalog'

@Component
export struct AppIcon {
  app: AppRow = new AppRow()
  @State private failed: boolean = false

  build() {
    Stack() {
      if (this.app.badge && !this.failed) {
        Image('data:image/png;base64,' + this.app.badge).width(42).height(42)
          .objectFit(ImageFit.Contain).onError(() => { this.failed = true })
      } else {
        Image($r('app.media.ic_apps')).width(22).height(22).fillColor($r('app.color.muted'))
      }
    }.width(42).height(42).borderRadius(13).clip(true).backgroundColor($r('app.color.hair'))
      .accessibilityLevel('no')
  }
}
