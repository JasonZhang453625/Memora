import {warmSweep} from './vendor/glass-sweep'
import {createRoot} from 'react-dom/client'
import {GlassActionButton} from './vendor/glass-action-button'

const BLUE = ['#0b3fb8', '#0a6cff', '#5aa9ff', '#d6e9ff']
const host = document.getElementById('root')!
const page = document.getElementById('page') as HTMLImageElement
const panel = document.getElementById('panel') as HTMLImageElement
let resolve: () => void, reject: () => void
const button = () => host.querySelector('button')!
const root = createRoot(host)
const bridge = (event: string) => window.flutter_inappwebview?.callHandler('redeemVisual',event)
function init(zh:boolean, dark:boolean){
  document.documentElement.style.colorScheme = dark?'dark':'light'
  root.render(<GlassActionButton size="lg" material="tinted" className="bg-[#0a6cff] text-white"
    pendingLabel={zh?'兑换中':'Redeeming'} successLabel={zh?'兑换成功':'Redeemed'}
    onAction={()=>new Promise<void>((ok,no)=>{resolve=ok;reject=no})}
    sweep={{from:'center',colors:BLUE,change:landed}}>
    {zh?'立即兑换':'Redeem now'}
  </GlassActionButton>)
  warmSweep()
}
function landed(){
  // The upstream sweep releases the inert button after its final frame.
  const start = performance.now()
  function check(now:number){
    if(button().inert || now-start<900) requestAnimationFrame(check)
    else {
      // Return the backdrop to Flutter before the sheet starts moving away.
      document.getElementById('backdrop')?.remove()
      requestAnimationFrame(()=>requestAnimationFrame(()=>bridge('finished')))
    }
  }
  requestAnimationFrame(check)
}
async function succeed(background:string, sheet:string){
  if(background && sheet) {
    page.src = 'data:image/png;base64,'+background
    panel.src = 'data:image/png;base64,'+sheet
    try {
      await Promise.all([page.decode(),panel.decode()])
      // drawDom samples the image, not its CSS filter. Bake in the modal scrim.
      const scene = document.createElement('canvas')
      scene.id = 'backdrop'
      scene.width = page.naturalWidth
      scene.height = page.naturalHeight
      const ctx = scene.getContext('2d')!
      ctx.drawImage(page,0,0)
      ctx.fillStyle = 'rgba(0,0,0,.54)'
      ctx.fillRect(0,0,scene.width,scene.height)
      const left = (scene.width-panel.naturalWidth)/2
      ctx.drawImage(panel,left,scene.height-panel.naturalHeight)
      scene.style.cssText='position:absolute;inset:0;width:100%;height:100%;max-width:none'
      document.body.insertBefore(scene,host)
    } catch { /* The button can still complete without a backdrop. */ }
  }
  resolve()
}
window.action = {
  init, position:(y:number)=>host.style.top=(y*innerHeight-24)+'px',
  start:()=>button().click(), fail:()=>reject?.(), succeed,
}
