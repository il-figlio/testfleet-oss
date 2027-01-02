import { expect, open, test } from 'one/test'

test('explore both build states', async () => {
  const app = await open('/')
  await expect(app.getByRole('button', { name: 'Copy' })).toExist()
  await app.getByRole('button', { name: 'Archive error' }).tap()
  await expect(app.getByText('Fieldnote demo · A missing App Group stops the archive. TestFleet shows how to fix it and retry.')).toExist()
  await app.getByRole('button', { name: 'Build overview' }).tap()
  await expect(app.getByText('Fieldnote demo · Five commits are queued for build 82, including a recording recovery fix.')).toExist()
})
