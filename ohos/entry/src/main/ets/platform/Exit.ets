import { http } from '@kit.NetworkKit'
import { maskedExit } from '../domain/State'

export async function inspectExit(dual: boolean = false, ipv6Only: boolean = false): Promise<string> {
  // Never start a separate IPv6 request when only IPv4 was requested for the VPN.
  if (ipv6Only && !dual) throw new Error('trace')
  const client = http.createHttp()
  try {
    client.enableAutoCookie(false)
    const response = await client.request('https://www.cloudflare.com/cdn-cgi/trace', {
      method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING, maxRedirects: 0,
      addressFamily: ipv6Only ? http.AddressFamily.ONLY_V6 : http.AddressFamily.ONLY_V4,
      usingProtocol: http.HttpProtocol.HTTP1_1, usingProxy: false, reuseConnections: false,
      remoteValidation: 'system', enablePartialChain: false,
      usingCache: false, maxLimit: 8192, connectTimeout: 5000, readTimeout: 8000,
      header: { 'Connection': 'close', 'Cache-Control': 'no-store', 'Accept-Encoding': 'identity' }
    })
    if (response.responseCode !== 200 || typeof response.result !== 'string') throw new Error('trace')
    return maskedExit(response.result as string)
  } catch {
    throw new Error('trace')
  } finally { client.destroy() }
}
