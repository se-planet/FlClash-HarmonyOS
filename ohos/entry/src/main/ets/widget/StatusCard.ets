@Entry
@Component
struct StatusCard {
  @LocalStorageProp('text') text: string = '待核对'
  @LocalStorageProp('stamp') stamp: string = '轻触查看'

  build() {
    FormLink({ action: 'router', abilityName: 'EntryAbility', params: { jump: 'home' } }) {
      Column({ space: 7 }) {
        Row({ space: 6 }) {
          Image($r('app.media.flclash')).width(23).height(23).borderRadius(8)
          Text($r('app.string.app_name')).fontSize(15).fontColor(Color.White)
        }
        Blank()
        Text(this.text).fontSize(21).fontWeight(FontWeight.Bold).fontColor(Color.White).maxLines(2)
        Text(this.stamp).fontColor('#FFF2F9').fontSize(12).maxLines(2)
      }.width('100%').height('100%').padding(16).alignItems(HorizontalAlign.Start)
      .linearGradient({ angle: 120, colors: [[$r('app.color.hero_start'), 0], [$r('app.color.hero_mid'), 0.56], [$r('app.color.hero_end'), 1]] })
    }
  }
}
