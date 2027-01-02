import { Field } from '../Field.web'
import { useState } from 'react'

const repo = 'https://github.com/il-figlio/testfleet-oss'
const command = 'curl -fsSL https://testfleet.roguelitelabs.xyz/install.sh | bash'
const screens = [
  { id: 'ready', name: 'Build overview', detail: 'Five commits are queued for build 82, including a recording recovery fix.' },
  { id: 'failed', name: 'Archive error', detail: 'A missing App Group stops the archive. TestFleet shows how to fix it and retry.' },
]

export default function Home() {
  const [screen, show] = useState(0)
  const [status, setStatus] = useState('Copy')
  const current = screens[screen]!
  async function copy() {
    try {
      await navigator.clipboard.writeText(command)
      setStatus('Copied')
    } catch {
      const code = document.querySelector('code')
      if (code) window.getSelection()?.selectAllChildren(code)
      setStatus('Select to copy')
    }
    setTimeout(() => setStatus('Copy'), 2300)
  }
  return <>
    <Field />
    <div id="shell">
      <header><a href="https://roguelitelabs.xyz/">Roguelite Labs</a></header>
      <main>
        <section className="intro">
          <h1><img src="/fleet.svg" width="42" height="42" alt="" />testfleet</h1>
          <p>Ship iOS builds from Git to TestFlight on your Mac.<br />Review commits, run tests and verify tester access.</p>
          <div className="terminal">
            <code>{command.slice(0, command.lastIndexOf('/'))}<wbr />{command.slice(command.lastIndexOf('/'))}</code>
            <button onClick={copy} aria-live="polite">{status}</button>
          </div>
          <p className="requires">macOS 15+ · Xcode with Swift 6</p>
          <nav>
            <a href={repo}>github</a>
            <a href="/install.sh">install script</a>
            <a href={repo + '#requirements'}>setup guide</a>
          </nav>
        </section>
        <section className="demo" aria-label="TestFleet for Mac">
          <div className="switch">
            {screens.map((item, index) =>
              <button key={item.id} aria-pressed={screen === index} onClick={() => show(index)}>{item.name}</button>)}
          </div>
          <figure>
            <a className="shot" href={'/' + current.id + '.png'} aria-label="Open full-size screenshot">
              <img src={'/' + current.id + '.png'} width="1120" height="700" alt={'TestFleet on macOS. ' + current.detail} />
            </a>
            <figcaption aria-live="polite">Fieldnote demo · {current.detail}</figcaption>
          </figure>
        </section>
      </main>
    </div>
  </>
}
