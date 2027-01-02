import { Slot } from 'one'

export default function Layout() {
  return <>
    <title>TestFleet — Ship iOS builds from Git to TestFlight</title>
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="description" content="An open-source Mac app and CLI to build, sign and ship iOS apps to TestFlight from a pushed commit." />
    <link rel="icon" href="/fleet.svg" />
    <link rel="stylesheet" href="/site.css" />
    <Slot />
  </>
}
