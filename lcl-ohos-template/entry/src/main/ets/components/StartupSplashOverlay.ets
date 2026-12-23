/**
 * 启动画面覆盖层：铺满主窗、主题色背景、Logo + 标题/副标题 + 进度指示。
 * 仅由页面在 StartupGate 揭示前挂载，透明度由父组件控制淡出；
 * 可见期间拦截指针事件，键盘等其它输入由页面 handler 门控。
 */
@Component
export struct StartupSplashOverlay {
  @Prop overlayOpacity: number = 1;

  build() {
    Column({ space: 12 }) {
      Image($r('app.media.startup_logo'))
        .width(96)
        .height(96)
        .objectFit(ImageFit.Contain)
      Text($r('app.string.startup_splash_title'))
        .fontSize(22)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.startup_splash_text_primary'))
        .maxLines(2)
        .textAlign(TextAlign.Center)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text($r('app.string.startup_splash_subtitle'))
        .fontSize(14)
        .fontColor($r('app.color.startup_splash_text_secondary'))
        .maxLines(2)
        .textAlign(TextAlign.Center)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      LoadingProgress()
        .width(24)
        .height(24)
        .color($r('app.color.startup_splash_accent'))
        .margin({ top: 8 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 24, right: 24, top: 24, bottom: 24 })
    .backgroundColor($r('app.color.startup_curtain_background'))
    .opacity(this.overlayOpacity)
    .hitTestBehavior(HitTestMode.Block)
  }
}
