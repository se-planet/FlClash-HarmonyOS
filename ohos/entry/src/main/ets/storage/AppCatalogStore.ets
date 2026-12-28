import { fileIo as fs } from '@kit.CoreFileKit'
import { Vault } from './Vault'
import { validAppBundle } from '../domain/State'
import { DeviceCatalog, parseCatalog } from '../domain/AppCatalog'

const localFile: string = 'device-apps-v1'
let writing: boolean = false

export function readCatalog(vault: Vault): Promise<DeviceCatalog> {
  return vault.read<DeviceCatalog>(localFile, new DeviceCatalog())
}

export function forgetCatalog(vault: Vault): void {
  if (writing) throw new Error('busy')
  const path = vault.dir + '/' + localFile
  try {
    if (fs.accessSync(path)) fs.unlinkSync(path)
  } catch { throw new Error('store') }
}

export async function acceptCatalog(vault: Vault, token: string): Promise<void> {
  if (writing || !/^apps-[a-f0-9]{32}$/.test(token)) throw new Error('catalog')
  const base = vault.dir + '/' + token
  const path = base + '.json'
  writing = true
  try {
    if (!fs.accessSync(path)) return
    let raw = ''
    try {
      const info = fs.lstatSync(path)
      if (!info.isFile() || info.size <= 0 || info.size > 2097152) throw new Error('size')
      raw = await fs.readText(path)
    } finally {
      fs.unlinkSync(path)
    }
    let previous = new DeviceCatalog()
    try { previous = await readCatalog(vault) } catch {}
    const catalog = parseCatalog(raw, validAppBundle, Date.now(), previous)
    await vault.save(localFile, catalog)
    AppStorage.setOrCreate('catalogChanged', token)
    const receipt = fs.openSync(base + '.ok', fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY)
    fs.closeSync(receipt)
  } catch {
    throw new Error('catalog')
  } finally {
    writing = false
  }
}
