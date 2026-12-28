import {test} from 'node:test'
import {gunzipSync} from 'node:zlib'
import assert from 'node:assert/strict'
import {stripTypeScriptTypes} from 'node:module'
import {readFileSync} from 'node:fs'
import {createHash} from 'node:crypto'

const code = readFileSync(new URL('../../ohos/entry/src/main/ets/storage/GeoStore.ets',import.meta.url),'utf8')
  .replace(/^import .*$/gm,'').replaceAll('export ','')
const raw = text => new TextEncoder().encode(text).buffer
const hash = bytes => createHash('sha256').update(new Uint8Array(bytes)).digest('hex')
const bundled = gunzipSync(readFileSync(new URL('./data/dbip-country-lite-2026-12.mmdb.gz',import.meta.url)))
function fixture() {
  const files = new Map()
  const current = 'cache/runtime/geoip.metadb'
  const requests = []
  const state = { valid:true, size:1048576, status:200 }
  const fs = {
    OpenMode:{}, async access(path) {return files.has(path)}, async mkdir(){},
    async open(fd) {return {fd}}, async close(){}, async fsync(){},
    async stat(fd){return {isFile:()=>true,size:files.get(fd).byteLength}},
    async write(fd,bytes) {
      files.set(fd,bytes.slice(0))
      if (state.damage && fd.endsWith('.part')) new Uint8Array(files.get(fd))[0]++
      return state.short?1:bytes.byteLength
    },
    async read(fd,bytes) {
      new Uint8Array(bytes).set(new Uint8Array(files.get(fd)))
      return bytes.byteLength
    },
    async listFile(path) {return [...files.keys()].map(k=>k.slice(path.length))},
    async rename(from,to) {
      if(state.deny) throw Error('rename')
      files.set(to,files.get(from))
      files.delete(from)
    },
    async unlink(path){files.delete(path)}
  }
  const cryptoFramework = {createMd(name) {
    assert.equal(name,'SHA256')
    const digest=createHash('sha256')
    return {async update({data}){digest.update(data)},async digest(){return {data:digest.digest()}}}
  }}
  const util={TextDecoder:{create:()=>({decodeToString:b=>new TextDecoder().decode(b)})}}
  const http={RequestMethod:{},HttpDataType:{},createHttp:()=>({
    enableAutoCookie:v=>assert.equal(v,false),destroy(){},
    async request(url,options){
      requests.push(url)
      assert.equal(options.remoteValidation,'system')
      if (url.includes('raw.githubusercontent.com')) {
        assert.equal(options.maxRedirects,0)
        const result=url.endsWith('.sha256sum')?raw(state.sum):state.bytes
        return {responseCode:state.alternate || 200,result}
      }
      const result=url.includes('/tags/')?raw(JSON.stringify({assets:[state.asset]})):state.bytes
      if(state.leave && result===state.bytes) state.valid=false
      return {responseCode:state.status,result}
    }
  })}
  const {GeoStore,GeoVersion,database}=Function('fs','cryptoFramework','util','http',
    stripTypeScriptTypes(code)+'\nreturn {GeoStore,GeoVersion,database}')(fs,cryptoFramework,util,http)
  const store=new GeoStore('cache')
  function supply(n) {
    const bytes=new Uint8Array(state.size).fill(n)
    bytes.set(new TextEncoder().encode('MaxMind.com Meta-geoip0'),state.size-100)
    state.bytes=bytes.buffer
    state.asset={name:'geoip.metadb',size:bytes.length,browser_download_url:database,digest:'sha256:'+hash(bytes)}
  }
  const update=(v,action='refresh')=>store.refresh(v,action,()=>state.valid)
  return {store,files,current,state,supply,update,requests,initial:new GeoVersion()}
}

test('bundled database, two releases, no-change check, verified rollback and built-in reset',async()=>{
  const {store,files,current,supply,update,requests,initial}=fixture()
  assert.equal(initial.hash,hash(bundled))
  supply(3)
  const first=await update(initial)
  assert.equal(hash(files.get(current)),first.hash)
  supply(4)
  const second=await update(first)
  assert.equal(second.previous,first.hash)
  assert.deepEqual(await store.inspect(),second)
  assert.deepEqual(await update(second),second)
  assert.equal(requests.length,5)
  assert.equal((await update(second,'rollback')).hash,first.hash)
  await update(await store.inspect(),'builtin')
  assert.equal(files.size,0)
  assert.deepEqual(await store.inspect(),initial)
})
for (const error of ['size','status','invalid','digest','host','format','damage','leave','deny','short','stale']) {
  test('Geo retains current after '+error,async()=>{
    const {store,files,current,state,supply,update,initial}=fixture()
    supply(1)
    const first=await update(initial)
    supply(2)
    if(error==='size') state.asset.size++
    if(error==='status') state.status=503
    if(error==='invalid') state.asset.digest=''
    if(error==='digest') state.asset.digest='sha256:'+'0'.repeat(64)
    if(error==='host') state.asset.browser_download_url='https://example.org/file'
    if(error==='format'){new Uint8Array(state.bytes).fill(0);state.asset.digest='sha256:'+hash(state.bytes)}
    if(['damage','leave','deny','short'].includes(error)) state[error]=true
    await assert.rejects(update(error==='stale'?initial:first))
    assert.equal(hash(files.get(current)),first.hash)
    assert.equal((await store.inspect()).hash,first.hash)
    assert.deepEqual([...files.keys()],[current])
  })
}

test('failed third release preserves the earlier rollback target and damaged rollback cannot activate',async()=>{
  const {store,files,current,state,supply,update,initial}=fixture()
  supply(1)
  const first=await update(initial)
  supply(2)
  const second=await update(first)
  supply(3)
  state.deny=true
  await assert.rejects(update(second))
  state.deny=false
  assert.equal((await store.inspect()).previous,first.hash)
  assert.equal(files.size,2)
  const backup=[...files.keys()].find(k=>k!==current)
  new Uint8Array(files.get(backup))[0]++
  await assert.rejects(update(second,'rollback'))
  assert.equal(hash(files.get(current)),second.hash)
})

for(const status of [403,429]) test('publisher checksum after API quota '+status+' and rollback on invalid alternate',async()=>{
  const {state,initial,supply,update,files,current,requests}=fixture()
  supply(7)
  state.status=status
  state.sum=hash(state.bytes)+'  geoip.metadb\n'
  const first=await update(initial)
  assert.equal(first.hash,hash(state.bytes))
  assert.equal(requests.length,3)
  assert.deepEqual(await update(first),first)
  assert.equal(requests.length,5)
  supply(8)
  for(const sum of ['','HTML',hash(state.bytes)+'  other','0'.repeat(64)+'  geoip.metadb\n']){
    state.sum=sum
    await assert.rejects(update(first))
    assert.equal(hash(files.get(current)),first.hash)
  }
  state.alternate=503
  await assert.rejects(update(first))
  assert.equal(hash(files.get(current)),first.hash)
})

test('repair checks corruption and authorization again before removing only GEOIP',async()=>{
  const {store,files,current,supply,update,initial}=fixture()
  supply(9)
  const first=await update(initial)
  await assert.rejects(store.repair(()=>true))
  assert.equal(hash(files.get(current)),first.hash)
  files.set(current,new ArrayBuffer(300))
  files.set('other',raw('keep'))
  await assert.rejects(store.repair(()=>false))
  assert.ok(files.has(current))
  assert.deepEqual(await store.repair(()=>true),initial)
  assert.deepEqual([...files.keys()],['other'])
})

test('DB-IP seed must match the pinned digest; previous Meta databases still open',async()=>{
  const {store,files,current,initial,supply,state}=fixture()
  files.set(current,Uint8Array.from(bundled).buffer)
  assert.deepEqual(await store.inspect(),initial)
  assert.match(initial.label(),/DB-IP/)
  const corrupted=Uint8Array.from(bundled)
  corrupted[10]^=1
  files.set(current,corrupted.buffer)
  await assert.rejects(store.inspect(),/format/)
  supply(3)
  files.set(current,state.bytes)
  assert.equal((await store.inspect()).installed(),true)
  await store.refresh(await store.inspect(),'builtin',()=>true)
  assert.equal(files.has(current),false)
  assert.deepEqual(await store.inspect(),initial)
})
