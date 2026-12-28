import { UIContext } from '@kit.ArkUI'
import { Panes } from './FoldLayout'

const backAction: Resource = $r('app.color.dialog_action')
const forwardAction: Resource = $r('app.color.dialog_destructive')

function appearance(context: UIContext, options: AlertDialogParam): void {
  options.alignment = DialogAlignment.Center
  const panes = AppStorage.get<Panes>('windowPanes')
  if (panes && panes.dialogWidth > 0) {
    options.width = context.px2vp(panes.dialogWidth)
    options.offset = { dx: (panes.left - panes.right) / 2 + 'px', dy: 0 }
  } else {
    const width = AppStorage.get<number>('windowWidthPx') ?? 0
    const available = width > 0 ? context.px2vp(width) - 40 : 0
    if (available >= 180) options.width = Math.min(392, available)
    // For a horizontal hinge the system can also follow orientation changes
    // while the dialog is open and keep buttons in the chosen pane.
    options.enableHoverMode = true
    options.hoverModeArea = panes?.dialogOnTop ? HoverModeAreaType.TOP_SCREEN : HoverModeAreaType.BOTTOM_SCREEN
  }
  options.cornerRadius = 28
  // System text follows live theme changes, so the dialog surface must follow it too.
}

// The platform owns spacing, pressed feedback, text scaling and the divider.
// Color follows position. Dismissal and focus are independent of the action's risk.
function textAction(button: AlertDialogButtonBaseOptions, color: Resource, focus: boolean): void {
  button.style = DialogButtonStyle.DEFAULT
  button.fontColor = color
  button.backgroundColor = Color.Transparent
  button.defaultFocus = focus
}

export class AppDialog {
  static show(context: UIContext, options: AlertDialogParamWithButtons, destructiveAction: boolean = false): void {
    appearance(context, options)
    textAction(options.primaryButton, backAction, true)
    textAction(options.secondaryButton, forwardAction, false)
    if (destructiveAction && options.autoCancel === undefined) options.autoCancel = false
    context.showAlertDialog(options)
  }

  static warning(context: UIContext, options: AlertDialogParamWithButtons): void {
    AppDialog.show(context, options, true)
  }

  static confirmRemoval(context: UIContext, title: string, message: string, label: string, run: () => void): void {
    AppDialog.warning(context, {
      title: title, message: message,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: label, action: run }
    })
  }

  static notice(context: UIContext, options: AlertDialogParamWithConfirm): void {
    appearance(context, options)
    if (options.confirm) textAction(options.confirm, backAction, true)
    context.showAlertDialog(options)
  }
}
