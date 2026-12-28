import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit'
import { Want } from '@kit.AbilityKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { lastCard } from './Cards'

export default class FlowForm extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const id = String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] || '')
    if (/^\d+$/.test(id)) {
      try {
        const marker = fs.openSync(this.context.filesDir + '/form-' + id, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY)
        fs.closeSync(marker)
      } catch {}
    }
    return formBindingData.createFormBindingData(lastCard(this.context.filesDir))
  }

  onUpdateForm(formId: string): void {
    formProvider.updateForm(formId, formBindingData.createFormBindingData(lastCard(this.context.filesDir))).catch(() => {})
  }

  onRemoveForm(formId: string): void {
    if (/^\d+$/.test(formId)) {
      try { fs.unlinkSync(this.context.filesDir + '/form-' + formId) } catch {}
    }
  }
}
