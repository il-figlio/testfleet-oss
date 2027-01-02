import { useState } from 'react'

const repo = 'https://github.com/il-figlio/testfleet-oss'
const command = 'curl -fsSL https://testfleet.roguelitelabs.xyz/install.sh | bash'
const screens = [
  { id: 'ready', name: 'Build overview', detail: 'Build 55 with its seven commits and estimated time for each release step.' },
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
    <header>
      <a className="brand" href="/"><img src="/fleet.svg" width="36" height="36" alt="" />TestFleet</a>
      <nav>
        <a href="/install.sh">Install script</a>
        <a className="git" href={repo}>GitHub <span aria-hidden="true">↗</span></a>
      </nav>
    </header>
    <main>
      <section className="intro">
        <h1>From Git to <em>TestFlight.</em></h1>
        <p>Build, sign and ship iOS apps from your Mac.<br />Track every release in one window or from the command line.</p>
        <div className="terminal">
          <code><span>{command.slice(0, 11)}</span>{command.slice(11, command.lastIndexOf("/"))}<wbr />{command.slice(command.lastIndexOf("/"))}</code>
          <button onClick={copy} aria-live="polite">{status}</button>
        </div>
        <small>macOS 15+ <b>·</b> Xcode with Swift 6 <b>·</b> Open source</small>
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
          <figcaption aria-live="polite">Harbor demo · {current.detail}</figcaption>
        </figure>
      </section>
      <section className="steps" aria-label="Release workflow">
        <article><span>01 / Source</span><h2>See what changed</h2><p>Review the commits in a build. TestFleet checks out the pushed revision in a clean workspace.</p></article>
        <article><span>02 / Build</span><h2>Try a dry run</h2><p>Run tests, archive and export a signed build on your Mac before you upload anything to Apple.</p></article>
        <article><span>03 / Release</span><h2>Verify access</h2><p>Send a build to your private TestFlight group and check with Apple that only you have access.</p></article>
      </section>
    </main>
    <footer><span>TestFleet by Roguelite Labs</span><a href={repo + '#requirements'}>Setup guide ↗</a></footer>
  </>
}
