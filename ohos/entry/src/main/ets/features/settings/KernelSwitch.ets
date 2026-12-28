import { Details, Library, Payload, Profile, Summary } from '../../domain/State'
import { compatibleKernel } from '../../domain/KernelPolicy'
import { probeKernel, profileRequest } from '../../platform/Core'
import { sample } from '../../platform/Import'
import { Vault } from '../../storage/Vault'

export async function switchChecked(vault: Vault, lib: Library, candidate: boolean, home: string,
  valid: () => boolean): Promise<void> {
  await vault.switchKernel(candidate, lib, async (p: Profile, body: Payload) => {
    const request = profileRequest(body.text, p.routing)
    request.revision = p.info.revision
    if (!compatibleKernel(p, await probeKernel<Details>(request, candidate))) throw new Error('revision')
  }, async () => {
    const state = await probeKernel<Summary>({ op: 'selftest', home: home, text: sample(false), mode: 'rule',
      custom: ['DOMAIN,private.example.org,REJECT'], fallback: 'DIRECT' }, candidate)
    if (!state.running || state.faults !== 0) throw new Error('kernel')
  }, valid)
}
