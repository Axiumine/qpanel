import type { Locator, Page } from '@playwright/test'

import { admin } from '../support/stack.ts'
import { closeToasts, confirmDialog, expect, expectScreen, expectToast, openSection, test } from '../support/test.ts'

// Datacenter providers, datacenters and their maps, servers, GPU models, SSH access and SSH identities. Each test makes its
// own rows and deletes them. Every address is loopback or from a documentation range: nothing leaves the stack.

const FALKENSTEIN = { query: 'falkenstein', name: 'Falkenstein, Vogtlandkreis, Saxony, Germany' }
const HELSINKI = 'Helsinki, Uusimaa, Finland'
const MILAN = { query: 'milan', name: 'Milan, Lombardy, Italy' }

type Place = typeof MILAN

const SERVER_IN_USE =
  'A service or a database node still runs on this server, or another server is reached through it. Move or delete those first.'

/** A public key line of OpenSSH, well formed and made of one repeated byte: nobody holds its private half. */
const publicKeyLine = (fill: number): string => {
  const field = (bytes: Buffer): Buffer => {
    const size = Buffer.alloc(4)
    size.writeUInt32BE(bytes.length)
    return Buffer.concat([size, bytes])
  }
  const blob = Buffer.concat([field(Buffer.from('ssh-ed25519')), field(Buffer.alloc(32, fill))])

  return `ssh-ed25519 ${blob.toString('base64')}`
}

/** A small square PNG, drawn by the browser. */
const squarePng = async (page: Page): Promise<Buffer> => {
  const base64 = await page.evaluate(() => {
    const canvas = document.createElement('canvas')
    canvas.width = 32
    canvas.height = 32
    const paint = canvas.getContext('2d') as CanvasRenderingContext2D
    paint.fillStyle = '#e8590c'
    paint.fillRect(0, 0, 32, 32)
    return canvas.toDataURL('image/png').split(',')[1] ?? ''
  })

  return Buffer.from(base64, 'base64')
}

const clipboard = (page: Page): Promise<string> => page.evaluate(() => navigator.clipboard.readText())

const invalid = async (field: Locator): Promise<void> => {
  await expect(field).toHaveAttribute('aria-invalid', 'true')
}

/** Through the dashboard, so that the section is mounted anew: no sort, filter or open form of before. */
const openFresh = async (page: Page, section: 'Datacenters' | 'Instances' | 'Settings' | 'SSH identities'): Promise<void> => {
  await openSection(page, 'Dashboard')
  await openSection(page, section)
}

const openSettingsTab = async (page: Page, tab: 'Datacenter providers' | 'GPUs'): Promise<void> => {
  await openFresh(page, 'Settings')
  await page.getByRole('navigation', { name: 'Settings sections' }).getByRole('link', { name: tab, exact: true }).click()
  await expect(page.getByRole('heading', { name: tab, exact: true })).toBeVisible()
}

const tableOf = (page: Page, name: string): Locator => page.getByRole('table', { name, exact: true })

const rowOf = (page: Page, table: string, text: string): Locator =>
  tableOf(page, table).getByRole('row').filter({ hasText: text })

/** Presses a bin, confirms, and waits for what the app says. */
const remove = async (page: Page, button: string, action: string, said: string): Promise<void> => {
  await closeToasts(page)
  await page.getByRole('button', { name: button, exact: true }).click()
  await confirmDialog(page, action)
  await expectToast(page, said)
  await closeToasts(page)
}

const createProvider = async (page: Page, name: string): Promise<void> => {
  await openSettingsTab(page, 'Datacenter providers')
  await page.getByRole('link', { name: 'New datacenter provider', exact: true }).click()
  await page.getByLabel('Name', { exact: true }).fill(name)
  await page.getByRole('button', { name: 'Save new datacenter provider' }).click()
  await expect(rowOf(page, 'Datacenter providers', name)).toBeVisible()
}

const deleteProvider = async (page: Page, name: string): Promise<void> => {
  await openSettingsTab(page, 'Datacenter providers')
  await remove(page, `Delete datacenter provider ${name}`, 'Delete datacenter provider', `Deleted ${name}.`)
  await expect(rowOf(page, 'Datacenter providers', name)).toHaveCount(0)
}

const searchPlace = async (page: Page, query: string): Promise<void> => {
  // The service sends one search a second to OpenStreetMap, for the whole panel.
  await page.waitForTimeout(1500)
  await page.getByLabel('GEO Region', { exact: true }).fill(query)
  await page.getByRole('button', { name: 'Search GEO Region' }).click()
}

const placeFound = (page: Page, name: string): Locator =>
  page.getByRole('list', { name: 'Places found' }).getByRole('button', { name, exact: true })

/** A datacenter's page with its lists read: each table is drawn only once the service has answered. */
const datacenterShown = async (page: Page, name: string): Promise<void> => {
  await expect(page.getByRole('heading', { level: 1, name, exact: true })).toBeVisible()
  await expect(tableOf(page, 'Servers')).toBeVisible()
  await expect(tableOf(page, 'Instances')).toBeVisible()
}

interface DatacenterFixture {
  provider?: string
  region?: string
  place?: Place
}

const createDatacenter = async (page: Page, name: string, fixture: DatacenterFixture = {}): Promise<void> => {
  await openFresh(page, 'Datacenters')
  await page.getByRole('link', { name: 'New datacenter', exact: true }).click()
  await page.getByLabel('Name', { exact: true }).fill(name)
  if (fixture.provider !== undefined) {
    await page.getByLabel('Provider', { exact: true }).selectOption({ label: fixture.provider })
  }
  if (fixture.region !== undefined) await page.getByLabel('Region', { exact: true }).fill(fixture.region)
  if (fixture.place !== undefined) {
    await searchPlace(page, fixture.place.query)
    await placeFound(page, fixture.place.name).click()
  }
  await page.getByRole('button', { name: 'Save new datacenter' }).click()
  await datacenterShown(page, name)
}

const openDatacenter = async (page: Page, name: string): Promise<void> => {
  await openFresh(page, 'Datacenters')
  await tableOf(page, 'Datacenters').getByRole('link', { name, exact: true }).click()
  await datacenterShown(page, name)
}

const deleteDatacenter = async (page: Page, name: string): Promise<void> => {
  await openFresh(page, 'Datacenters')
  await remove(page, `Delete datacenter ${name}`, 'Delete datacenter', `Deleted ${name}.`)
  await expect(rowOf(page, 'Datacenters', name)).toHaveCount(0)
}

/** On a datacenter's page. */
const addServer = async (page: Page, name: string): Promise<void> => {
  await page.getByRole('button', { name: 'Add server', exact: true }).click()
  await page.getByLabel('Server name', { exact: true }).fill(name)
  await page.getByLabel('CPU type', { exact: true }).selectOption('VIRTUAL')
  await page.getByRole('button', { name: 'Save new server' }).click()
  await expect(tableOf(page, 'Servers').getByRole('link', { name, exact: true })).toBeVisible()
}

const openServer = async (page: Page, datacenter: string, server: string): Promise<void> => {
  await openDatacenter(page, datacenter)
  await tableOf(page, 'Servers').getByRole('link', { name: server, exact: true }).click()
  await expect(page.getByRole('heading', { level: 1, name: server, exact: true })).toBeVisible()
}

/** Every server of a datacenter, then the datacenter. */
const deleteDatacenterWithServers = async (page: Page, datacenter: string, servers: string[]): Promise<void> => {
  await openDatacenter(page, datacenter)
  for (const server of servers) {
    await remove(page, `Delete server ${server}`, 'Delete server', `Deleted ${server}.`)
    await expect(rowOf(page, 'Servers', server)).toHaveCount(0)
  }
  await deleteDatacenter(page, datacenter)
}

/** Presses a zoom button of a map, and waits for the view to be saved by the operation of that name. */
const zoom = async (page: Page, map: Locator, button: 'Zoom in' | 'Zoom out', operation: string): Promise<void> => {
  const saved = page.waitForResponse((response) => response.request().postData()?.includes(operation) === true)
  await map.getByRole('button', { name: button }).click()
  expect((await saved).status()).toBe(200)
}

const sshAddress = (page: Page): Locator => page.getByRole('region', { name: 'SSH address', exact: true })

/** On a server's page: an endpoint on the given host, with no knock. */
const addEndpoint = async (page: Page, host: string): Promise<void> => {
  await page.getByRole('button', { name: 'Add SSH address' }).click()
  await page.getByLabel('Host', { exact: true }).fill(host)
  await page.getByRole('button', { name: 'Save SSH address' }).click()
  await expect(sshAddress(page).getByText(host, { exact: true })).toBeVisible()
}

/** Fills the endpoint form that is open with a knock on ports nothing listens to. */
const fillKnockingEndpoint = async (page: Page): Promise<void> => {
  await page.getByLabel('Host', { exact: true }).fill('127.0.0.1')
  await page.getByLabel('SSH port', { exact: true }).fill('22')
  await page.getByRole('button', { name: 'Add knock port' }).click()
  await page.getByLabel('Port of knock 1', { exact: true }).fill('1111')
  await page.getByRole('button', { name: 'Add knock port' }).click()
  await page.getByLabel('Port of knock 2', { exact: true }).fill('2222')
  await page.getByLabel('Protocol of knock 2', { exact: true }).selectOption('UDP')
  await page.getByRole('button', { name: 'Add closing port' }).click()
  await page.getByLabel('Port of closing 1', { exact: true }).fill('3333')
  await page.getByLabel('Pause between knocks (ms)', { exact: true }).fill('200')
  await page.getByLabel('Port stays open for (seconds)', { exact: true }).fill('30')
}

const sshUser = (page: Page, username: string): Locator =>
  page.getByRole('article', { name: `SSH user ${username}`, exact: true })

const addSshUser = async (page: Page, username: string): Promise<void> => {
  await page.getByRole('button', { name: 'Add SSH user' }).click()
  await page.getByRole('group', { name: 'New SSH user' }).getByLabel('Username', { exact: true }).fill(username)
  await page.getByRole('button', { name: 'Save new SSH user' }).click()
  await expect(sshUser(page, username)).toBeVisible()
}

/** Presses an eye. The password of the admin is asked again when it was typed more than ten minutes ago. */
const reveal = async (page: Page, button: string, shown: Locator): Promise<void> => {
  await page.getByRole('button', { name: button, exact: true }).click()
  const ask = page.getByRole('alertdialog')
  await expect(ask.or(shown).first()).toBeVisible()
  if (await ask.isVisible()) {
    await ask.getByLabel('Password', { exact: true }).fill(admin.password)
    await ask.getByRole('button', { name: 'Confirm password' }).click()
    await expect(ask).toBeHidden()
  }
  await expect(shown).toBeVisible()
}

test('datacenter providers are listed, added, refused, edited and deleted', async ({ signedInPage: page }) => {
  test.slow()
  const table = tableOf(page, 'Datacenter providers')
  const name = page.getByLabel('Name', { exact: true })

  await test.step('empty list', async () => {
    await openSettingsTab(page, 'Datacenter providers')
    await expect(page.getByText('No datacenter providers found.')).toBeVisible()
    await expectScreen(page, 'provider-list-empty.png')
  })

  await test.step('the form refuses a blank name, a bad address and a file that is no image', async () => {
    await page.getByRole('link', { name: 'New datacenter provider', exact: true }).click()
    await expect(page.getByRole('heading', { name: 'New datacenter provider' })).toBeVisible()

    await page.getByLabel('Website', { exact: true }).fill('not-an-address')
    await page
      .getByLabel('Logo', { exact: true })
      .setInputFiles({ name: 'logo.txt', mimeType: 'text/plain', buffer: Buffer.from('not an image') })
    await expect(page.getByText('The logo must be a PNG, JPEG, WebP or SVG image.')).toBeVisible()
    await page.getByRole('button', { name: 'Save new datacenter provider' }).click()
    await expect(page.getByText('Enter the provider name.')).toBeVisible()
    await invalid(name)
    await invalid(page.getByLabel('Website', { exact: true }))
    await invalid(page.getByLabel('Logo', { exact: true }))
    await expectScreen(page, 'provider-form-refused.png')
  })

  await test.step('create with every field', async () => {
    await name.fill('Prov Alpha')
    await page.getByLabel('Website', { exact: true }).fill('https://alpha.example.com')
    await page.getByLabel('Username', { exact: true }).fill('alpha-user')
    await page.getByLabel('Password', { exact: true }).fill('fake-pw-1')
    // An SVG is drawn under the page's own Content-Security-Policy; the PNG then takes its place.
    await page.getByLabel('Logo', { exact: true }).setInputFiles({
      name: 'logo.svg',
      mimeType: 'image/svg+xml',
      buffer: Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20"/></svg>')
    })
    const preview = page.getByRole('img', { name: 'Logo preview' })
    await expect(preview).toHaveAttribute('src', /^data:image\/svg\+xml;base64,/)
    await expect.poll(() => preview.evaluate((image: HTMLImageElement) => image.naturalWidth)).toBeGreaterThan(0)
    await page
      .getByLabel('Logo', { exact: true })
      .setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: await squarePng(page) })
    await expect(preview).toHaveAttribute('src', /^data:image\/png;base64,/)
    await page.getByLabel('Own color on the map').check()
    await page.getByLabel('Map color').fill('#ff8800')
    await expectScreen(page, 'provider-form-filled.png')
    await page.getByRole('button', { name: 'Save new datacenter provider' }).click()

    await expect(rowOf(page, 'Datacenter providers', 'Prov Alpha')).toContainText('alpha-user')
    await createProvider(page, 'Prov Beta')
    await expect(rowOf(page, 'Datacenter providers', 'Prov Beta')).toContainText('No password stored')
    await expectScreen(page, 'provider-list.png')
  })

  await test.step('a taken name is refused', async () => {
    await page.getByRole('link', { name: 'New datacenter provider', exact: true }).click()
    await name.fill('Prov Alpha')
    await page.getByRole('button', { name: 'Save new datacenter provider' }).click()
    await expectToast(page, 'A datacenter provider with this name already exists. Choose another name.')
    await invalid(name)
    await expectScreen(page, 'provider-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('link', { name: 'Cancel datacenter provider form' }).click()
    await expect(table).toBeVisible()
  })

  await test.step('sort, filter and search', async () => {
    const header = table.getByRole('columnheader', { name: /^Name/ })
    await table.getByRole('button', { name: /^Name/ }).click()
    await expect(header).toHaveAttribute('aria-sort', 'ascending')
    await table.getByRole('button', { name: /^Name/ }).click()
    await expect(header).toHaveAttribute('aria-sort', 'descending')
    await expect(table.locator('tbody tr').first()).toContainText('Prov Beta')

    await page.getByRole('combobox', { name: 'Filter Password' }).selectOption('set')
    await expect(rowOf(page, 'Datacenter providers', 'Prov Beta')).toHaveCount(0)
    await expect(rowOf(page, 'Datacenter providers', 'Prov Alpha')).toBeVisible()
    await page.getByRole('combobox', { name: 'Filter Password' }).selectOption('')

    const search = page.getByLabel('Search datacenter providers', { exact: true })
    await search.fill('Beta')
    await search.press('Enter')
    await expect(rowOf(page, 'Datacenter providers', 'Prov Alpha')).toHaveCount(0)
    await search.fill('')
    await search.press('Enter')
    await expect(rowOf(page, 'Datacenter providers', 'Prov Alpha')).toBeVisible()
  })

  await test.step('reveal and copy the password', async () => {
    const line = page.getByRole('group', { name: 'Password of Prov Alpha', exact: true })
    await reveal(page, 'Show password of Prov Alpha', line.getByText('fake-pw-1', { exact: true }))
    await expectScreen(page, 'provider-password-revealed.png')
    await page.getByRole('button', { name: 'Copy password of Prov Alpha', exact: true }).click()
    await expectToast(page, 'Password copied.')
    await expect.poll(() => clipboard(page)).toBe('fake-pw-1')
    await closeToasts(page)
    await page.getByRole('button', { name: 'Hide password of Prov Alpha', exact: true }).click()
  })

  await test.step('edit: remove the logo and the password', async () => {
    await page.getByRole('link', { name: 'Edit datacenter provider Prov Alpha', exact: true }).click()
    await expect(name).toHaveValue('Prov Alpha')
    await expect(page.getByRole('img', { name: 'Logo preview' })).toBeVisible()
    await expectScreen(page, 'provider-form-edit.png')

    await page.getByRole('button', { name: 'Remove logo' }).click()
    await page.getByRole('button', { name: 'Remove password' }).click()
    await expect(page.getByText('The logo will be removed when you save.')).toBeVisible()
    await expect(page.getByText('The password will be removed when you save.')).toBeVisible()
    await page.getByLabel('Username', { exact: true }).fill('alpha-admin')
    await page.getByRole('button', { name: 'Save datacenter provider' }).click()

    const row = rowOf(page, 'Datacenter providers', 'Prov Alpha')
    await expect(row).toContainText('alpha-admin')
    await expect(row).toContainText('No password stored')
    await expect(row.locator('img')).toHaveCount(0)
  })

  await test.step('delete', async () => {
    await closeToasts(page)
    await page.getByRole('button', { name: 'Delete datacenter provider Prov Alpha', exact: true }).click()
    await expect(page.getByRole('alertdialog')).toContainText('Delete this datacenter provider?')
    await expectScreen(page, 'provider-delete-confirm.png')
    await confirmDialog(page, 'Delete datacenter provider')
    await expectToast(page, 'Deleted Prov Alpha.')
    await remove(page, 'Delete datacenter provider Prov Beta', 'Delete datacenter provider', 'Deleted Prov Beta.')
    await expect(page.getByText('No datacenter providers found.')).toBeVisible()
    await openSection(page, 'Dashboard')
  })
})

test('datacenters are added with a GEO Region, shown on maps, edited and deleted', async ({ signedInPage: page }) => {
  test.slow()
  const name = page.getByLabel('Name', { exact: true })
  const region = page.getByLabel('Region', { exact: true })
  const map = page.getByRole('application', { name: 'Datacenter map' })

  await test.step('empty list and map', async () => {
    await openFresh(page, 'Datacenters')
    await expect(page.getByText('No datacenters found.')).toBeVisible()
    await expect(map).toBeVisible()
    await expectScreen(page, 'datacenter-list-empty.png')
  })

  await createProvider(page, 'Prov Gamma')

  await test.step('the form refuses a datacenter with no name and no region', async () => {
    await openFresh(page, 'Datacenters')
    await page.getByRole('link', { name: 'New datacenter', exact: true }).click()
    await expect(page.getByRole('heading', { name: 'New datacenter' })).toBeVisible()
    await page.getByRole('button', { name: 'Save new datacenter' }).click()
    await expect(page.getByText('Enter the datacenter name.')).toBeVisible()
    await expect(page.getByText('Enter a region, or choose a GEO Region.')).toBeVisible()
    await invalid(name)
    await invalid(region)
    await expectScreen(page, 'datacenter-form-refused.png')
  })

  await test.step('search a place, choose it, drop it and choose another', async () => {
    await searchPlace(page, 'zzz')
    await expect(page.getByText('No place found.')).toBeVisible()
    // Every place of the faked search holds an "a".
    await searchPlace(page, 'a')
    await expect(placeFound(page, MILAN.name)).toBeVisible()
    await expect(placeFound(page, FALKENSTEIN.name)).toBeVisible()
    await expectScreen(page, 'datacenter-places.png')
    await placeFound(page, HELSINKI).click()
    await expect(page.getByText(`${HELSINKI} (60.1699, 24.9384)`)).toBeVisible()
    await page.getByRole('button', { name: 'Remove GEO Region' }).click()
    await expect(page.getByText(`${HELSINKI} (60.1699, 24.9384)`)).toHaveCount(0)

    await searchPlace(page, FALKENSTEIN.query)
    await placeFound(page, FALKENSTEIN.name).click()
    await name.fill('DC Falkenstein')
    await page.getByLabel('Provider', { exact: true }).selectOption({ label: 'Prov Gamma' })
    await region.fill('fsn1')
    await page.getByLabel('Notes', { exact: true }).fill('Main site.')
    await expectScreen(page, 'datacenter-form-filled.png')
    await page.getByRole('button', { name: 'Save new datacenter' }).click()
  })

  await test.step('detail page with flag and map', async () => {
    await datacenterShown(page, 'DC Falkenstein')
    await expect(page.getByText('No instances here yet.')).toBeVisible()
    const details = page.getByRole('region', { name: 'Details' })
    await expect(details).toContainText('Prov Gamma')
    await expect(details).toContainText(FALKENSTEIN.name)
    await expect(page.getByRole('img', { name: 'Flag of Germany' })).toBeVisible()
    const site = page.getByRole('application', { name: 'Map of DC Falkenstein' })
    await expect(site.getByTitle('DC Falkenstein')).toBeVisible()
    await expect(page.getByText('No servers yet.')).toBeVisible()
    await expectScreen(page, 'datacenter-detail.png')

    // The view of this map is kept.
    await zoom(page, site, 'Zoom in', 'SaveDatacenterDetailMapView')
  })

  await test.step('a second datacenter, and one with no place', async () => {
    await createDatacenter(page, 'DC Milan', { region: 'mil1', place: MILAN })
    await createDatacenter(page, 'DC Rack', { region: 'rack 3' })
    await expect(page.getByText('No servers yet.')).toBeVisible()
    await expect(page.getByRole('application')).toHaveCount(0)
    await expectScreen(page, 'datacenter-detail-no-place.png')
  })

  await test.step('list and map', async () => {
    await openFresh(page, 'Datacenters')
    await expect(rowOf(page, 'Datacenters', 'DC Rack')).toBeVisible()
    await expect(map.getByTitle('DC Falkenstein')).toBeVisible()
    await expect(map.getByTitle('DC Milan')).toBeVisible()
    await expectScreen(page, 'datacenter-list.png')

    await map.getByTitle('DC Falkenstein').click()
    const popup = page.locator('.leaflet-popup-content')
    await expect(popup).toContainText('No servers')
    await expect(popup).toContainText('Prov Gamma')
    await expectScreen(page, 'datacenter-map-popup.png')
    await popup.getByRole('link', { name: 'DC Falkenstein' }).click()
    await expect(page.getByRole('heading', { level: 1, name: 'DC Falkenstein' })).toBeVisible()
  })

  await test.step('sort, filter, search and the saved view of the map', async () => {
    await openFresh(page, 'Datacenters')
    const table = tableOf(page, 'Datacenters')
    await table.getByRole('button', { name: /^Name/ }).click()
    await table.getByRole('button', { name: /^Name/ }).click()
    await expect(table.getByRole('columnheader', { name: /^Name/ })).toHaveAttribute('aria-sort', 'descending')
    await expect(table.locator('tbody tr').first()).toContainText('DC Rack')

    await page.getByRole('textbox', { name: 'Filter GEO Region', exact: true }).fill('lombardy')
    await expect(rowOf(page, 'Datacenters', 'DC Rack')).toHaveCount(0)
    await expect(rowOf(page, 'Datacenters', 'DC Milan')).toBeVisible()
    await page.getByRole('textbox', { name: 'Filter GEO Region', exact: true }).fill('')

    const search = page.getByLabel('Search datacenters', { exact: true })
    await search.fill('Rack')
    await search.press('Enter')
    await expect(rowOf(page, 'Datacenters', 'DC Milan')).toHaveCount(0)
    await expect(rowOf(page, 'Datacenters', 'DC Rack')).toBeVisible()

    // In and out again: the view is saved each time, and ends where it began.
    await zoom(page, map, 'Zoom in', 'SaveDatacenterMapView')
    await zoom(page, map, 'Zoom out', 'SaveDatacenterMapView')
  })

  await test.step('a taken name is refused', async () => {
    await page.getByRole('link', { name: 'New datacenter', exact: true }).click()
    await name.fill('DC Milan')
    await region.fill('mil2')
    await page.getByRole('button', { name: 'Save new datacenter' }).click()
    await expectToast(page, 'A datacenter with this name already exists. Choose another name.')
    await invalid(name)
    await expectScreen(page, 'datacenter-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('link', { name: 'Cancel datacenter form' }).click()
    await expect(rowOf(page, 'Datacenters', 'DC Milan')).toBeVisible()
  })

  await test.step('edit', async () => {
    await page.getByRole('link', { name: 'Edit datacenter DC Falkenstein', exact: true }).click()
    await expect(name).toHaveValue('DC Falkenstein')
    await expect(region).toHaveValue('fsn1')
    await expectScreen(page, 'datacenter-form-edit.png')
    await region.fill('fsn2')
    await page.getByRole('button', { name: 'Save datacenter', exact: true }).click()
    await expect(page.getByRole('region', { name: 'Details' })).toContainText('fsn2')
  })

  await test.step('a provider in use cannot be deleted', async () => {
    await openSettingsTab(page, 'Datacenter providers')
    await page.getByRole('button', { name: 'Delete datacenter provider Prov Gamma', exact: true }).click()
    await confirmDialog(page, 'Delete datacenter provider')
    await expectToast(page, 'A datacenter still uses this provider. Give it another provider first.')
    await expectScreen(page, 'provider-in-use.png', [], { toasts: true })
    await closeToasts(page)
  })

  await test.step('delete', async () => {
    await openFresh(page, 'Datacenters')
    // Before the dialog: behind it the map cannot be asked for, and it is read after the table.
    await expect(map.getByTitle('DC Falkenstein')).toBeVisible()
    await page.getByRole('button', { name: 'Delete datacenter DC Falkenstein', exact: true }).click()
    await expect(page.getByRole('alertdialog')).toContainText('Delete this datacenter?')
    await expectScreen(page, 'datacenter-delete-confirm.png')
    await confirmDialog(page, 'Delete datacenter')
    await expectToast(page, 'Deleted DC Falkenstein.')
    await expect(rowOf(page, 'Datacenters', 'DC Falkenstein')).toHaveCount(0)
    await remove(page, 'Delete datacenter DC Milan', 'Delete datacenter', 'Deleted DC Milan.')
    await remove(page, 'Delete datacenter DC Rack', 'Delete datacenter', 'Deleted DC Rack.')
    await expect(page.getByText('No datacenters found.')).toBeVisible()
    await deleteProvider(page, 'Prov Gamma')
    await openSection(page, 'Dashboard')
  })
})

test('servers have hardware, addresses and reverse DNS, and hold what they use', async ({ signedInPage: page }) => {
  test.slow()
  const serverName = page.getByLabel('Server name', { exact: true })
  const table = tableOf(page, 'Servers')

  await openSettingsTab(page, 'GPUs')
  await page.getByRole('button', { name: 'Add GPU model' }).click()
  await page.getByLabel('GPU model name', { exact: true }).fill('Accel Srv')
  await page.getByRole('button', { name: 'Save new GPU model' }).click()
  await expect(rowOf(page, 'GPU models', 'Accel Srv')).toBeVisible()
  await openFresh(page, 'Settings')
  await page.getByRole('button', { name: 'Add ISO image' }).click()
  await page.getByLabel('ISO image name', { exact: true }).fill('Rescue Srv')
  await page.getByRole('button', { name: 'Save new ISO image' }).click()
  await expect(page.getByRole('list', { name: 'ISO images' })).toContainText('Rescue Srv')
  await createProvider(page, 'Prov Delta')
  await createDatacenter(page, 'DC Servers', { provider: 'Prov Delta', region: 'srv1', place: MILAN })

  await test.step('the form refuses a blank name and a bad address', async () => {
    await page.getByRole('button', { name: 'Add server', exact: true }).click()
    await expect(serverName).toBeVisible()
    await page.getByLabel('Public IPv4', { exact: true }).fill('300.1.1.1')
    await page.getByRole('button', { name: 'Save new server' }).click()
    await expect(page.getByText('Enter the server name.')).toBeVisible()
    await expect(page.getByText('Enter IPv4 addresses, such as 203.0.113.5.')).toBeVisible()
    await invalid(serverName)
    await invalid(page.getByLabel('Public IPv4', { exact: true }))
    await expectScreen(page, 'server-form-refused.png')
  })

  await test.step('create with every field', async () => {
    await serverName.fill('web-alpha')
    // A fixed day: left blank it is today, and the edit form would show another one in every run.
    await page.getByLabel('Purchase date', { exact: true }).fill('2020-01-15')
    await page.getByLabel('Public IPv4', { exact: true }).fill('192.0.2.10')
    await page.getByLabel('Public IPv6', { exact: true }).fill('2001:db8:1::/64\n2001:db8::10')
    await page.getByLabel('Private IPv4', { exact: true }).fill('198.51.100.10')
    await page.getByLabel('Floating IPv4 or IPv6', { exact: true }).fill('203.0.113.10')
    await page.getByLabel('Reverse DNS of 192.0.2.10', { exact: true }).fill('web1.example.com')
    await page.getByLabel('Reverse DNS of 2001:db8::10', { exact: true }).fill('web1-six.example.com')
    await page.getByLabel('Server notes', { exact: true }).fill('Front machine.')
    await page.getByLabel('Server model', { exact: true }).fill('PowerEdge R640')
    await page.getByLabel('CPU type', { exact: true }).selectOption('PHYSICAL')
    await page.getByLabel('CPU model', { exact: true }).fill('EPYC 7302')
    await page.getByLabel('CPU sockets', { exact: true }).fill('2')
    await page.getByLabel('Cores per CPU', { exact: true }).fill('16')
    await page.getByLabel('Threads per CPU', { exact: true }).fill('32')
    await page.getByLabel('RAM (GB)', { exact: true }).fill('64')
    await page.getByRole('button', { name: 'Add disk' }).click()
    await page.getByLabel('Disk 1 size (GB)', { exact: true }).fill('480')
    await page.getByLabel('Disk 1 PCIe Gen', { exact: true }).selectOption('4')
    await page.getByLabel('Disk 1 model', { exact: true }).fill('PM9A3')
    await page.getByRole('button', { name: 'Add disk' }).click()
    await page.getByLabel('Disk 2 size (GB)', { exact: true }).fill('2000')
    await page.getByLabel('Disk 2 technology', { exact: true }).selectOption('HDD')
    // A hardware mirror of two NVMe disks, what a new group starts as.
    await page.getByRole('button', { name: 'Add RAID group' }).click()
    await page.getByLabel('Group 1 disk 1 size (GB)', { exact: true }).fill('960')
    await page.getByLabel('Group 1 disk 2 size (GB)', { exact: true }).fill('960')
    await page.getByRole('button', { name: 'Add GPU' }).click()
    await page.getByLabel('GPU 1 model', { exact: true }).selectOption({ label: 'Accel Srv' })
    await page.getByLabel('GPU 1 quantity', { exact: true }).fill('2')
    await page.getByRole('button', { name: 'Add network card' }).click()
    await page.getByLabel('Network card 1 ports', { exact: true }).fill('2')
    await page.getByLabel('Network card 1 port speed', { exact: true }).selectOption('25000')
    await page.getByLabel('Network card 1 model', { exact: true }).fill('ConnectX-5')
    await page.getByLabel('Monthly price', { exact: true }).fill('125')
    await page.getByLabel('Renewed', { exact: true }).selectOption({ label: 'Every 12 months' })
    await page.getByLabel('ISO image', { exact: true }).selectOption({ label: 'Rescue Srv' })
    await expectScreen(page, 'server-form-filled.png')
    await page.getByRole('button', { name: 'Save new server' }).click()

    const row = rowOf(page, 'Servers', 'web-alpha')
    await expect(row).toContainText('64 GB')
    await expect(row).toContainText('4,400 GB total')
    await addServer(page, 'web-beta')
    await expectScreen(page, 'server-list.png')
  })

  await test.step('a taken name is refused', async () => {
    await page.getByRole('button', { name: 'Add server', exact: true }).click()
    await serverName.fill('web-alpha')
    await page.getByLabel('CPU type', { exact: true }).selectOption('VIRTUAL')
    await page.getByRole('button', { name: 'Save new server' }).click()
    await expectToast(page, 'This datacenter already has a server of that name. Choose another name.')
    await invalid(serverName)
    await expectScreen(page, 'server-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel server form' }).click()
  })

  await test.step('sort and filter', async () => {
    await table.getByRole('button', { name: /^Name/ }).click()
    await table.getByRole('button', { name: /^Name/ }).click()
    await expect(table.locator('tbody tr').first()).toContainText('web-beta')
    // The column counts the sockets of a physical CPU.
    await page.getByRole('spinbutton', { name: 'Filter CPUs min' }).fill('2')
    await expect(rowOf(page, 'Servers', 'web-beta')).toHaveCount(0)
    await expect(rowOf(page, 'Servers', 'web-alpha')).toBeVisible()
  })

  await test.step('a database instance runs on a server', async () => {
    await openFresh(page, 'Instances')
    await page.getByRole('link', { name: 'New instance', exact: true }).click()
    await page.getByLabel('Name', { exact: true }).fill('dc-db')
    await page.getByLabel('Version', { exact: true }).fill('16.4')
    await page.getByLabel('Production', { exact: true }).check()
    const node = page.getByRole('group', { name: 'Node 1', exact: true })
    await node.getByLabel('Datacenter', { exact: true }).selectOption({ label: 'DC Servers' })
    await node.getByLabel('Host', { exact: true }).selectOption({ label: 'web-alpha' })
    // A blank IP is the server's private address.
    await expect(node.getByLabel('IP', { exact: true })).toHaveAttribute('placeholder', '198.51.100.10')
    await page.getByRole('button', { name: 'Save new instance' }).click()
    await expect(page.getByRole('heading', { level: 1, name: 'dc-db' })).toBeVisible()

    // A datacenter's name in the list of instances opens the datacenter.
    await openFresh(page, 'Instances')
    await rowOf(page, 'Instances', 'dc-db').getByRole('link', { name: 'DC Servers', exact: true }).click()
    await datacenterShown(page, 'DC Servers')
    const instances = tableOf(page, 'Instances')
    await expect(rowOf(page, 'Instances', 'dc-db')).toContainText('1 node')
    await expectScreen(page, 'datacenter-instances.png')

    await instances.getByRole('button', { name: /^Name/ }).click()
    await expect(instances.getByRole('columnheader', { name: /^Name/ })).toHaveAttribute('aria-sort', 'ascending')
    await instances.getByRole('textbox', { name: 'Filter Name' }).fill('dc-')
    await instances.getByRole('combobox', { name: 'Filter Environments' }).selectOption('PRODUCTION')
    await instances.getByRole('combobox', { name: 'Filter Engine' }).selectOption('POSTGRES')
    await expect(rowOf(page, 'Instances', 'dc-db')).toBeVisible()
    await expectScreen(page, 'datacenter-instances-filtered.png')
    await instances.getByRole('combobox', { name: 'Filter Engine' }).selectOption('MONGODB')
    await expect(page.getByText('No instances here yet.')).toBeVisible()
    await instances.getByRole('combobox', { name: 'Filter Engine' }).selectOption('')
    await expect(rowOf(page, 'Instances', 'dc-db')).toBeVisible()

    await page.getByRole('button', { name: 'Delete server web-alpha', exact: true }).click()
    await confirmDialog(page, 'Delete server')
    await expectToast(page, SERVER_IN_USE)
    await expectScreen(page, 'server-in-use.png', [], { toasts: true })
    await closeToasts(page)

    // The instance goes before the server it runs on.
    await instances.getByRole('link', { name: 'dc-db', exact: true }).click()
    await page.getByRole('button', { name: 'Delete instance', exact: true }).click()
    await confirmDialog(page, 'Delete instance')
    await expect(page.getByRole('heading', { level: 1, name: 'Instances' })).toBeVisible()
    await expect(rowOf(page, 'Instances', 'dc-db')).toHaveCount(0)
  })

  await test.step('a datacenter with servers and a GPU in a server cannot be deleted', async () => {
    await openFresh(page, 'Datacenters')
    await expect(page.getByRole('application', { name: 'Datacenter map' }).getByTitle('DC Servers')).toBeVisible()
    await page.getByRole('button', { name: 'Delete datacenter DC Servers', exact: true }).click()
    await confirmDialog(page, 'Delete datacenter')
    await expectToast(page, 'This datacenter still hosts instance nodes or servers. Move or delete them first.')
    await expectScreen(page, 'datacenter-in-use.png', [], { toasts: true })
    await closeToasts(page)

    const map = page.getByRole('application', { name: 'Datacenter map' })
    await map.getByTitle('DC Servers').click()
    await expect(page.locator('.leaflet-popup-content')).toContainText('Servers: web-alpha, web-beta')

    await openSettingsTab(page, 'GPUs')
    await page.getByRole('button', { name: 'Delete GPU model Accel Srv', exact: true }).click()
    await confirmDialog(page, 'Delete GPU model')
    await expectToast(page, 'A server still has this GPU model. Remove it from that server first.')
    await expectScreen(page, 'gpu-in-use.png', [], { toasts: true })
    await closeToasts(page)

    await openFresh(page, 'Settings')
    await page.getByRole('button', { name: 'Delete ISO image Rescue Srv', exact: true }).click()
    await confirmDialog(page, 'Delete ISO image')
    await expectToast(page, 'A server still has this ISO image. Give that server another one first.')
    await expectScreen(page, 'iso-in-use.png', [], { toasts: true })
    await closeToasts(page)
  })

  await test.step('the servers of the provider', async () => {
    await openFresh(page, 'Datacenters')
    await tableOf(page, 'Datacenters').getByRole('link', { name: 'Prov Delta', exact: true }).click()
    await expect(page.getByRole('heading', { name: 'Servers of Prov Delta' })).toBeVisible()
    await expect(rowOf(page, 'Servers', 'web-beta')).toContainText('DC Servers')
    await expect(rowOf(page, 'Servers', 'web-alpha')).toBeVisible()
    await expectScreen(page, 'provider-servers.png')
    await table.getByRole('link', { name: 'web-alpha', exact: true }).click()
  })

  await test.step('server page', async () => {
    await expect(page.getByRole('heading', { level: 1, name: 'web-alpha' })).toBeVisible()
    await expect(rowOf(page, 'IP addresses', '192.0.2.10')).toContainText('web1.example.com')
    await expect(tableOf(page, 'IP addresses')).toContainText('2001:db8:1::/64')
    const info = page.getByRole('region', { name: 'Server info' })
    await expect(info).toContainText('PowerEdge R640')
    await expect(info).toContainText('Physical: 2 × EPYC 7302, 16 cores and 32 threads each')
    await expect(info).toContainText('480 GB NVMe Gen 4 (PM9A3)')
    await expect(info).toContainText('2 × 25 Gbit/s (ConnectX-5)')
    await expect(info).toContainText('Hardware RAID 1: 960 GB NVMe, 960 GB NVMe')
    await expect(info).toContainText('Accel Srv × 2')
    await expect(info).toContainText('€125.00')
    await expect(info).toContainText('Every 12 months')
    await expect(info).toContainText('Next renewal')
    await expect(info).toContainText('Rescue Srv')
    await expect(page.getByText('No SSH address yet.')).toBeVisible()
    await expectScreen(page, 'server-detail.png')
  })

  await test.step('edit on the server page', async () => {
    await page.getByRole('button', { name: 'Edit server', exact: true }).click()
    await expect(page.getByLabel('CPU sockets', { exact: true })).toHaveValue('2')
    await expect(page.getByLabel('GPU 1 quantity', { exact: true })).toHaveValue('2')
    await expect(page.getByLabel('Purchase date', { exact: true })).toHaveValue('2020-01-15')
    await expectScreen(page, 'server-form-edit.png')
    await page.getByLabel('RAM (GB)', { exact: true }).fill('128')
    await page.getByRole('button', { name: 'Remove disk 2', exact: true }).click()
    await page.getByRole('button', { name: 'Remove GPU 1' }).click()
    await page.getByRole('button', { name: 'Save server', exact: true }).click()
    await expect(page.getByRole('region', { name: 'Server info' })).toContainText('128 GB')
    await expect(page.getByRole('region', { name: 'Server info' })).not.toContainText('Accel Srv')
    await expect(page.getByRole('region', { name: 'Server info' })).toContainText('Hardware RAID 1')
  })

  await test.step('edit on the datacenter page and delete', async () => {
    await openDatacenter(page, 'DC Servers')
    await page.getByRole('button', { name: 'Edit server web-beta', exact: true }).click()
    await expect(serverName).toHaveValue('web-beta')
    await serverName.fill('web-gamma')
    await page.getByRole('button', { name: 'Save server', exact: true }).click()
    await expect(table.getByRole('link', { name: 'web-gamma', exact: true })).toBeVisible()

    await page.getByRole('button', { name: 'Delete server web-gamma', exact: true }).click()
    await expect(page.getByRole('alertdialog')).toContainText('Delete this server?')
    await expectScreen(page, 'server-delete-confirm.png')
    await confirmDialog(page, 'Delete server')
    await expectToast(page, 'Deleted web-gamma.')
    await expect(rowOf(page, 'Servers', 'web-gamma')).toHaveCount(0)

    await deleteDatacenterWithServers(page, 'DC Servers', ['web-alpha'])
    await deleteProvider(page, 'Prov Delta')
    await openSettingsTab(page, 'GPUs')
    await remove(page, 'Delete GPU model Accel Srv', 'Delete GPU model', 'Deleted Accel Srv.')
    await expect(page.getByText('No GPU models yet.')).toBeVisible()
    await openFresh(page, 'Settings')
    await remove(page, 'Delete ISO image Rescue Srv', 'Delete ISO image', 'Deleted Rescue Srv.')
    await expect(page.getByText('No ISO images yet.')).toBeVisible()
    await openSection(page, 'Dashboard')
  })
})

test('GPU models are added, refused, renamed and deleted', async ({ signedInPage: page }) => {
  const field = page.getByLabel('GPU model name', { exact: true })

  await openSettingsTab(page, 'GPUs')
  await expect(page.getByText('No GPU models yet.')).toBeVisible()
  await expectScreen(page, 'gpu-list-empty.png')

  await page.getByRole('button', { name: 'Add GPU model' }).click()
  await page.getByRole('button', { name: 'Save new GPU model' }).click()
  await expect(page.getByText('Enter the GPU model name.')).toBeVisible()
  await invalid(field)
  await expectScreen(page, 'gpu-form-refused.png')

  await field.fill('Accel One')
  await page.getByRole('button', { name: 'Save new GPU model' }).click()
  await expect(rowOf(page, 'GPU models', 'Accel One')).toBeVisible()
  await page.getByRole('button', { name: 'Add GPU model' }).click()
  await field.fill('Accel Two')
  await page.getByRole('button', { name: 'Save new GPU model' }).click()
  await expect(rowOf(page, 'GPU models', 'Accel Two')).toBeVisible()
  await expectScreen(page, 'gpu-list.png')

  await page.getByRole('button', { name: 'Add GPU model' }).click()
  await field.fill('Accel One')
  await page.getByRole('button', { name: 'Save new GPU model' }).click()
  await expectToast(page, 'There is already a GPU model of that name. Choose another name.')
  await invalid(field)
  await expectScreen(page, 'gpu-name-taken.png', [], { toasts: true })
  await closeToasts(page)
  await page.getByRole('button', { name: 'Cancel GPU model form' }).click()

  await page.getByRole('button', { name: 'Rename GPU model Accel Two', exact: true }).click()
  await expect(field).toHaveValue('Accel Two')
  await field.fill('Accel Max')
  await page.getByRole('button', { name: 'Save GPU model' }).click()
  await expect(rowOf(page, 'GPU models', 'Accel Max')).toBeVisible()

  const table = tableOf(page, 'GPU models')
  await table.getByRole('button', { name: /^Name/ }).click()
  await table.getByRole('button', { name: /^Name/ }).click()
  await expect(table.locator('tbody tr').first()).toContainText('Accel One')
  await page.getByRole('textbox', { name: 'Filter Name' }).fill('max')
  await expect(rowOf(page, 'GPU models', 'Accel One')).toHaveCount(0)
  await page.getByRole('textbox', { name: 'Filter Name' }).fill('')

  await page.getByRole('button', { name: 'Delete GPU model Accel Max', exact: true }).click()
  await expect(page.getByRole('alertdialog')).toContainText('Delete this GPU model?')
  await expectScreen(page, 'gpu-delete-confirm.png')
  await confirmDialog(page, 'Delete GPU model')
  await expectToast(page, 'Deleted Accel Max.')
  await remove(page, 'Delete GPU model Accel One', 'Delete GPU model', 'Deleted Accel One.')
  await expect(page.getByText('No GPU models yet.')).toBeVisible()
  await openSection(page, 'Dashboard')
})

test('the SSH address, the other addresses and the host keys of a server', async ({ signedInPage: page }) => {
  test.slow()
  const card = sshAddress(page)
  const host = page.getByLabel('Host', { exact: true })
  const port = page.getByLabel('SSH port', { exact: true })

  await createDatacenter(page, 'DC Access', { region: 'acc1' })
  await addServer(page, 'ssh-access')
  await tableOf(page, 'Servers').getByRole('link', { name: 'ssh-access', exact: true }).click()

  await test.step('a server with no SSH access', async () => {
    await expect(page.getByText('No SSH address yet.')).toBeVisible()
    await expect(page.getByText('No host key yet.')).toBeVisible()
    await expect(page.getByText('No SSH users yet.')).toBeVisible()
    await expectScreen(page, 'ssh-server-empty.png')
  })

  await test.step('the SSH address refuses a bad host and port', async () => {
    await page.getByRole('button', { name: 'Add SSH address' }).click()
    await host.fill('http://bad.example.com')
    await port.fill('0')
    await page.getByRole('button', { name: 'Save SSH address' }).click()
    await expect(page.getByText('Enter a host name or an IP address, with no user, port or scheme.')).toBeVisible()
    await expect(page.getByText('Enter a port from 1 to 65535.')).toBeVisible()
    await invalid(host)
    await invalid(port)
    await expectScreen(page, 'ssh-address-refused.png')
  })

  await test.step('add it, with a knock', async () => {
    await fillKnockingEndpoint(page)
    await expectScreen(page, 'ssh-address-form.png')
    await page.getByRole('button', { name: 'Save SSH address' }).click()
    await expect(card).toContainText('127.0.0.1')
    await expect(card).toContainText('1111/tcp → 2222/udp')
    await expect(card).toContainText('3333/tcp')
    await expect(card).toContainText('200 ms')
    await expect(card).toContainText('30 seconds')
    await expectScreen(page, 'ssh-address.png')

    await page.getByRole('button', { name: 'Edit SSH address' }).click()
    await expect(page.getByLabel('Port of knock 2', { exact: true })).toHaveValue('2222')
    await page.getByRole('button', { name: 'Move knock 2 up' }).click()
    await expect(page.getByLabel('Port of knock 1', { exact: true })).toHaveValue('2222')
    await page.getByRole('button', { name: 'Cancel SSH address form' }).click()
    await expect(card).toContainText('1111/tcp → 2222/udp')
  })

  await test.step('other addresses', async () => {
    const others = page.getByRole('region', { name: 'Other SSH addresses' })
    await expect(others).toContainText('No other address.')
    await page.getByRole('button', { name: 'Edit other addresses' }).click()
    await page.getByRole('button', { name: 'Add address' }).click()
    await page.getByLabel('Label of address 1', { exact: true }).fill('lan')
    await page.getByLabel('Host of address 1', { exact: true }).fill('2001:db8::20')
    await page.getByLabel('SSH port of address 1', { exact: true }).fill('22')
    await page.getByRole('button', { name: 'Add address' }).click()
    await page.getByLabel('Label of address 2', { exact: true }).fill('vpn')
    await page.getByLabel('Host of address 2', { exact: true }).fill('198.51.100.20')
    await page.getByLabel('SSH port of address 2', { exact: true }).fill('2200')
    await page.getByRole('button', { name: 'Move address 2 up' }).click()
    await expect(page.getByLabel('Label of address 1', { exact: true })).toHaveValue('vpn')
    await page.getByRole('button', { name: 'Save other addresses' }).click()
    await expect(others.getByRole('listitem')).toHaveCount(2)
    await expect(others.getByRole('listitem').first()).toContainText('198.51.100.20:2200')

    await page.getByRole('button', { name: 'Edit other addresses' }).click()
    await page.getByLabel('Label of address 2', { exact: true }).fill('vpn')
    await page.getByRole('button', { name: 'Save other addresses' }).click()
    await expectToast(page, 'Two addresses have the same label. Give each its own.')
    await expectScreen(page, 'ssh-addresses-label-taken.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel other addresses form' }).click()
    await expect(others.getByRole('listitem')).toHaveCount(2)
  })

  await test.step('host keys', async () => {
    const keys = page.getByRole('region', { name: 'Host keys' })
    const line = page.getByLabel('Host key line', { exact: true })
    await page.getByRole('button', { name: 'Add host key' }).click()
    await line.fill('not a key')
    await page.getByRole('button', { name: 'Save new host key' }).click()
    await expect(
      page.getByText('Paste one public key line: its type and its base64, as in ssh_host_ed25519_key.pub.')
    ).toBeVisible()
    await invalid(line)
    await line.fill(`${publicKeyLine(1)} host@example.test`)
    await page.getByRole('button', { name: 'Save new host key' }).click()
    await expect(keys.getByRole('group', { name: /^Host key SHA256:/ })).toBeVisible()
    await page.getByRole('button', { name: 'Copy known_hosts lines' }).click()
    await expect.poll(() => clipboard(page)).toContain('127.0.0.1,')
    await closeToasts(page)
    await expectScreen(page, 'ssh-host-keys.png')

    await page.getByRole('button', { name: 'Add host key' }).click()
    await line.fill(publicKeyLine(1))
    await page.getByRole('button', { name: 'Save new host key' }).click()
    await expectToast(page, 'This server already has that host key. Paste another one, or close the form.')
    await invalid(line)
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel host key form' }).click()

    await page.getByRole('button', { name: /^Delete host key SHA256:/ }).click()
    await confirmDialog(page, 'Delete host key')
    await expectToast(page, 'Deleted the host key.')
    await expect(page.getByText('No host key yet.')).toBeVisible()
  })

  await test.step('delete the SSH address', async () => {
    await closeToasts(page)
    await page.getByRole('button', { name: 'Delete SSH address' }).click()
    await expect(page.getByRole('alertdialog')).toContainText('Delete the SSH address?')
    await confirmDialog(page, 'Delete SSH address')
    await expectToast(page, 'Deleted the SSH address.')
    await expect(page.getByText('No SSH address yet.')).toBeVisible()
    await deleteDatacenterWithServers(page, 'DC Access', ['ssh-access'])
    await openSection(page, 'Dashboard')
  })
})

test('the system users of a server', async ({ signedInPage: page }) => {
  test.slow()
  const account = rowOf(page, 'System users', 'deploy')
  const username = page.getByLabel('Username', { exact: true })
  const password = page.getByLabel('Password', { exact: true })
  const shell = page.getByLabel('Shell', { exact: true })
  const notes = page.getByLabel('Notes', { exact: true })

  await createDatacenter(page, 'DC System', { region: 'sys1' })
  await addServer(page, 'system-users')
  await tableOf(page, 'Servers').getByRole('link', { name: 'system-users', exact: true }).click()
  await expect(page.getByText('No system users yet.')).toBeVisible()

  await test.step('add a system user', async () => {
    await page.getByRole('button', { name: 'Add system user' }).click()
    await username.fill('deploy')
    await password.fill('fake-pw-system')
    await expect(shell).toHaveAttribute('placeholder', '/bin/bash, /bin/sh')
    await shell.fill('/bin/bash')
    await notes.fill('Deploys the sites.')
    await expectScreen(page, 'system-user-form.png')
    await page.getByRole('button', { name: 'Save new system user' }).click()

    await expect(account).toContainText('/bin/bash')
    await expect(account).toContainText('Deploys the sites.')
    await expectScreen(page, 'system-user.png')
  })

  await test.step('a taken name is refused', async () => {
    await page.getByRole('button', { name: 'Add system user' }).click()
    await username.fill('deploy')
    await page.getByRole('button', { name: 'Save new system user' }).click()
    await expectToast(page, 'This server already has a system user of that name. Choose another name.')
    await invalid(username)
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel system user form' }).click()
  })

  await test.step('reveal the password, then remove it', async () => {
    const shown = account.getByText('fake-pw-system', { exact: true })
    await reveal(page, 'Show password of deploy', shown)
    await page.getByRole('button', { name: 'Edit system user deploy', exact: true }).click()
    await expect(shell).toHaveValue('/bin/bash')
    await page.getByRole('button', { name: 'Remove password', exact: true }).click()
    await page.getByRole('button', { name: 'Save system user', exact: true }).click()
    await expect(page.getByRole('group', { name: 'Password of deploy', exact: true })).toHaveCount(0)
  })

  await test.step('delete the user and the server', async () => {
    await closeToasts(page)
    await remove(page, 'Delete system user deploy', 'Delete system user', 'Deleted the system user deploy.')
    await expect(page.getByText('No system users yet.')).toBeVisible()
    await deleteDatacenterWithServers(page, 'DC System', ['system-users'])
    await openSection(page, 'Dashboard')
  })
})

test('SSH users, their secrets, keys, commands and knock', async ({ signedInPage: page }) => {
  test.slow()
  const user = sshUser(page, 'deploy')
  const keys = page.getByRole('region', { name: 'Keys of deploy' })
  const username = page.getByLabel('Username', { exact: true })
  const label = page.getByLabel('Label', { exact: true })

  await createDatacenter(page, 'DC Keys', { region: 'key1' })
  await addServer(page, 'ssh-keys')
  await tableOf(page, 'Servers').getByRole('link', { name: 'ssh-keys', exact: true }).click()
  await page.getByRole('button', { name: 'Add SSH address' }).click()
  await fillKnockingEndpoint(page)
  await page.getByRole('button', { name: 'Save SSH address' }).click()
  await expect(sshAddress(page)).toContainText('1111/tcp → 2222/udp')
  await page.getByRole('button', { name: 'Edit other addresses' }).click()
  await page.getByRole('button', { name: 'Add address' }).click()
  await page.getByLabel('Label of address 1', { exact: true }).fill('vpn')
  await page.getByLabel('Host of address 1', { exact: true }).fill('198.51.100.20')
  await page.getByLabel('SSH port of address 1', { exact: true }).fill('2200')
  await page.getByRole('button', { name: 'Save other addresses' }).click()
  await expect(page.getByRole('list', { name: 'Addresses' })).toContainText('vpn')

  await test.step('the user form refuses a bad name, then a way with no step', async () => {
    await page.getByRole('button', { name: 'Add SSH user' }).click()
    await username.fill('-bad')
    await page.getByRole('button', { name: 'Save new SSH user' }).click()
    await expect(
      page.getByText('Use letters, digits and . - _ @ \\ $, starting with a letter, a digit or _ (at most 128).')
    ).toBeVisible()
    await invalid(username)
    await expectScreen(page, 'ssh-user-name-refused.png')

    // The ways are checked once the name passes.
    await username.fill('deploy')
    await page.getByRole('button', { name: 'Remove step 1 of way 1' }).click()
    await page.getByRole('button', { name: 'Save new SSH user' }).click()
    await expect(page.getByText('Every way to log in needs at least one step.')).toBeVisible()
  })

  await test.step('add a user with two ways to log in', async () => {
    await page.getByLabel('Add a step to way 1', { exact: true }).selectOption({ label: 'Public key' })
    await page.getByRole('button', { name: 'Add way to log in' }).click()
    await page.getByLabel('Add a step to way 2', { exact: true }).selectOption({ label: 'One-time code' })
    await page.getByLabel('Add a step to way 2', { exact: true }).selectOption({ label: 'Password' })
    await page.getByRole('button', { name: 'Move step 2 of way 2 earlier' }).click()
    await page.getByLabel('Password of way 2', { exact: true }).fill('fake-pw-2')
    await page.getByLabel('One-time code secret of way 2', { exact: true }).fill('fake-otp-1')
    await page.getByLabel('Notes of way 2', { exact: true }).fill('Code on the phone.')
    await expectScreen(page, 'ssh-user-form.png')
    await page.getByRole('button', { name: 'Save new SSH user' }).click()

    const ways = page.getByRole('list', { name: 'Ways deploy logs in' })
    await expect(ways).toContainText('Public key')
    await expect(ways).toContainText('Password, then one-time code')
    await expect(keys).toContainText('No keys.')
    await expect(user).toContainText('No shared identities.')
    await expectScreen(page, 'ssh-user.png')
  })

  await test.step('a taken user name is refused', async () => {
    await page.getByRole('button', { name: 'Add SSH user' }).click()
    await username.fill('deploy')
    await page.getByRole('button', { name: 'Save new SSH user' }).click()
    await expectToast(page, 'This server already has a user of that name. Choose another name.')
    await invalid(username)
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel SSH user form' }).click()
  })

  await test.step('keys of each kind', async () => {
    await page.getByRole('button', { name: 'Add key to deploy' }).click()
    await label.fill('laptop')
    await page.getByLabel('Public key', { exact: true }).fill('not a key')
    await page.getByRole('button', { name: 'Save new key' }).click()
    await expect(page.getByText('Paste one public key line, as in a .pub file.')).toBeVisible()
    await invalid(page.getByLabel('Public key', { exact: true }))
    await page.getByLabel('Public key', { exact: true }).fill(publicKeyLine(2))
    await page.getByLabel('Key file location', { exact: true }).fill('~/.ssh/id_e2e')
    await page.getByLabel('Private key', { exact: true }).fill('fake-key-1')
    await page.getByLabel('Passphrase', { exact: true }).fill('fake-pass-1')
    await expectScreen(page, 'ssh-key-form.png')
    await page.getByRole('button', { name: 'Save new key' }).click()
    await expect(page.getByRole('group', { name: 'Key laptop', exact: true })).toBeVisible()

    await page.getByRole('button', { name: 'Add key to deploy' }).click()
    await page.getByLabel('Kind', { exact: true }).selectOption({ label: 'Certificate' })
    await label.fill('signed')
    await page.getByLabel('Certificate', { exact: true }).fill(publicKeyLine(3))
    await page.getByRole('button', { name: 'Save new key' }).click()
    await expect(page.getByText('Paste one certificate line, as in a -cert.pub file.')).toBeVisible()
    await invalid(page.getByLabel('Certificate', { exact: true }))
    await page
      .getByLabel('Certificate', { exact: true })
      .fill(publicKeyLine(3).replace('ssh-ed25519', 'ssh-ed25519-cert-v01@openssh.com'))
    await page.getByRole('button', { name: 'Save new key' }).click()
    await expect(page.getByRole('group', { name: 'Key signed', exact: true })).toBeVisible()

    await page.getByRole('button', { name: 'Add key to deploy' }).click()
    await page.getByLabel('Kind', { exact: true }).selectOption({ label: 'Security key (passkey)' })
    await label.fill('token')
    await page.getByLabel('PIN', { exact: true }).fill('fake-pin-1')
    await page.getByRole('button', { name: 'Save new key' }).click()
    await expect(page.getByRole('group', { name: 'Key token', exact: true })).toBeVisible()
    await expectScreen(page, 'ssh-keys.png')

    await page.getByRole('button', { name: 'Add key to deploy' }).click()
    await label.fill('laptop')
    await page.getByRole('button', { name: 'Save new key' }).click()
    await expectToast(page, 'This user already has a key with that label. Choose another label.')
    await invalid(label)
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel key form' }).click()
  })

  await test.step('reveal and copy the secrets', async () => {
    const stored = (name: string, value: string): Locator =>
      page.getByRole('group', { name, exact: true }).getByText(value, { exact: true })

    await reveal(page, 'Show password of deploy (way 2)', stored('Password of deploy (way 2)', 'fake-pw-2'))
    await reveal(
      page,
      'Show one-time code secret of deploy (way 2)',
      stored('One-time code secret of deploy (way 2)', 'fake-otp-1')
    )
    await reveal(page, 'Show private key of laptop of deploy', stored('Private key of laptop of deploy', 'fake-key-1'))
    await expectScreen(page, 'ssh-secrets-revealed.png')

    await page.getByRole('button', { name: 'Copy passphrase of laptop of deploy', exact: true }).click()
    await expectToast(page, 'Passphrase copied.')
    await expect.poll(() => clipboard(page)).toBe('fake-pass-1')
    await closeToasts(page)
    await page.getByRole('button', { name: 'Hide password of deploy (way 2)', exact: true }).click()
    await page.getByRole('button', { name: 'Hide one-time code secret of deploy (way 2)', exact: true }).click()
    await page.getByRole('button', { name: 'Hide private key of laptop of deploy', exact: true }).click()
  })

  await test.step('commands', async () => {
    await page.getByRole('button', { name: 'Show commands of deploy' }).click()
    const commands = page.getByRole('region', { name: 'Commands of deploy' })
    await expect(commands.locator('pre').filter({ hasText: "ssh -i '~/.ssh/id_e2e'" }).first()).toBeVisible()
    await expect(commands).toContainText('knock -d 200 127.0.0.1 1111:tcp 2222:udp')
    await expect(commands).toContainText('qPanel sends the knock to 127.0.0.1.')
    await expectScreen(page, 'ssh-commands.png')

    await page.getByRole('button', { name: 'Copy Log in with public key of deploy', exact: true }).click()
    await expect.poll(() => clipboard(page)).toContain("'deploy@127.0.0.1'")
    await page.getByRole('button', { name: 'Copy ~/.ssh/config of deploy', exact: true }).click()
    await expect.poll(() => clipboard(page)).toContain('User deploy')
    await closeToasts(page)

    await page.getByLabel('Address to reach deploy', { exact: true }).selectOption({ label: 'vpn (198.51.100.20)' })
    await expect(commands).toContainText("'deploy@198.51.100.20'")
    await expect(commands).toContainText('-p 2200')
  })

  await test.step('knock: the target is loopback, so nothing leaves the machine', async () => {
    await page.getByRole('button', { name: 'Send knock to open the SSH port of ssh-keys' }).click()
    await expectToast(page, 'The opening knock packets were sent to ssh-keys. This does not show that the port is open.')
    await expectScreen(page, 'ssh-knock-sent.png', [], { toasts: true })
    // One notice in a picture: whether the first is still up once the second has come depends on time.
    await closeToasts(page)
    await page.getByRole('button', { name: 'Send knock to close the SSH port of ssh-keys' }).click()
    await expectToast(page, 'The closing knock packets were sent to ssh-keys. This does not show that the port is closed.')
    await expectScreen(page, 'ssh-knock-closed.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('button', { name: 'Hide commands of deploy' }).click()
  })

  await test.step('edit a key and the user', async () => {
    await page.getByRole('button', { name: 'Edit key laptop of deploy', exact: true }).click()
    await expect(label).toHaveValue('laptop')
    await page.getByRole('button', { name: 'Remove passphrase' }).click()
    await expect(page.getByText('The passphrase will be removed when you save.')).toBeVisible()
    await label.fill('desktop')
    await page.getByRole('button', { name: 'Save key', exact: true }).click()
    await expect(page.getByRole('group', { name: 'Key desktop', exact: true })).toBeVisible()
    await expect(page.getByRole('group', { name: 'Passphrase of desktop of deploy', exact: true })).toHaveCount(0)

    await page.getByRole('button', { name: 'Edit SSH user deploy', exact: true }).click()
    await expect(username).toHaveValue('deploy')
    await expect(page.getByLabel('Notes of way 2', { exact: true })).toHaveValue('Code on the phone.')
    await expectScreen(page, 'ssh-user-edit.png')
    await page.getByRole('button', { name: 'Remove way 2' }).click()
    await page.getByRole('button', { name: 'Save SSH user', exact: true }).click()
    await expect(page.getByRole('list', { name: 'Ways deploy logs in' }).getByRole('listitem')).toHaveCount(1)
  })

  await test.step('delete a key, the user and the server', async () => {
    await closeToasts(page)
    await page.getByRole('button', { name: 'Delete key token of deploy', exact: true }).click()
    await expect(page.getByRole('alertdialog')).toContainText('Delete this key?')
    await confirmDialog(page, 'Delete key')
    await expectToast(page, 'Deleted the key token.')
    await expect(page.getByRole('group', { name: 'Key token', exact: true })).toHaveCount(0)
    await remove(page, 'Delete SSH user deploy', 'Delete SSH user', 'Deleted the user deploy.')
    await expect(page.getByText('No SSH users yet.')).toBeVisible()
    await deleteDatacenterWithServers(page, 'DC Keys', ['ssh-keys'])
    await openSection(page, 'Dashboard')
  })
})

test('shared SSH identities and a server reached through another', async ({ signedInPage: page }) => {
  test.slow()
  const label = page.getByLabel('Label', { exact: true })
  const identity = (name: string): Locator => page.getByRole('article', { name: `Identity ${name}`, exact: true })

  await test.step('add identities', async () => {
    await openFresh(page, 'SSH identities')
    await expect(page.getByText('No identities found.')).toBeVisible()
    await expectScreen(page, 'identity-list-empty.png')

    await page.getByRole('button', { name: 'New SSH identity' }).click()
    await page.getByRole('button', { name: 'Save new identity' }).click()
    await expect(page.getByText('Enter a label.')).toBeVisible()
    await invalid(label)
    await label.fill('shared-laptop')
    await page.getByLabel('Public key', { exact: true }).fill(publicKeyLine(4))
    await page.getByLabel('Key file location', { exact: true }).fill('~/.ssh/id_shared')
    await page.getByLabel('Private key', { exact: true }).fill('fake-key-2')
    await page.getByRole('button', { name: 'Save new identity' }).click()
    await expect(identity('shared-laptop')).toContainText('Used by 0 users')

    await page.getByRole('button', { name: 'New SSH identity' }).click()
    await page.getByLabel('Kind', { exact: true }).selectOption({ label: 'Security key (passkey)' })
    await label.fill('shared-token')
    await page.getByRole('button', { name: 'Save new identity' }).click()
    await expect(identity('shared-token')).toBeVisible()
    await expectScreen(page, 'identity-list.png')

    await page.getByRole('button', { name: 'New SSH identity' }).click()
    await label.fill('shared-laptop')
    await page.getByRole('button', { name: 'Save new identity' }).click()
    await expectToast(page, 'There is already an identity with that label. Choose another label.')
    await invalid(label)
    await expectScreen(page, 'identity-label-taken.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel key form' }).click()
  })

  await test.step('search and edit', async () => {
    const search = page.getByLabel('Search identities', { exact: true })
    await search.fill('token')
    await search.press('Enter')
    await expect(identity('shared-laptop')).toHaveCount(0)
    await expect(identity('shared-token')).toBeVisible()
    await search.fill('')
    await search.press('Enter')
    await expect(identity('shared-laptop')).toBeVisible()

    await page.getByRole('button', { name: 'Edit identity shared-token', exact: true }).click()
    await expect(label).toHaveValue('shared-token')
    await label.fill('shared-yubi')
    await page.getByRole('button', { name: 'Save identity', exact: true }).click()
    await expect(identity('shared-yubi')).toBeVisible()
  })

  await createDatacenter(page, 'DC Jump', { region: 'jmp1' })
  await addServer(page, 'bastion')
  await addServer(page, 'inner')
  await openServer(page, 'DC Jump', 'bastion')
  await addEndpoint(page, '192.0.2.40')
  await addSshUser(page, 'jumper')

  await test.step('reach a server through another', async () => {
    await openServer(page, 'DC Jump', 'inner')
    await page.getByRole('button', { name: 'Add SSH address' }).click()
    await page.getByLabel('Host', { exact: true }).fill('198.51.100.50')
    await page.getByLabel('Reached through', { exact: true }).selectOption({ label: 'bastion (DC Jump): jumper' })
    await page.getByRole('button', { name: 'Save SSH address' }).click()
    await expect(sshAddress(page).getByRole('link', { name: 'bastion', exact: true })).toBeVisible()
    await expect(sshAddress(page)).toContainText('jumper@192.0.2.40:22')
    await addSshUser(page, 'deploy')
  })

  await test.step('link a shared identity', async () => {
    await page.getByRole('button', { name: 'Link identity to deploy' }).click()
    await page.getByRole('combobox', { name: 'Identity to link to deploy' }).click()
    await expect(page.getByRole('option', { name: 'shared-laptop', exact: true })).toBeVisible()
    await expectScreen(page, 'ssh-identity-picker.png')
    await page.getByRole('option', { name: 'shared-laptop', exact: true }).click()
    await expect(page.getByRole('group', { name: 'Identity shared-laptop', exact: true })).toBeVisible()

    await page.getByRole('button', { name: 'Show commands of deploy' }).click()
    const commands = page.getByRole('region', { name: 'Commands of deploy' })
    await expect(commands).toContainText("-J 'jumper@192.0.2.40:22'")
    await expect(commands).toContainText("-i '~/.ssh/id_shared'")
    // qPanel knocks only a server it reaches directly.
    await expect(commands.getByRole('button', { name: /^Send knock/ })).toHaveCount(0)
    await expectScreen(page, 'ssh-jump-commands.png')
  })

  await test.step('what another server goes through cannot be deleted', async () => {
    await openServer(page, 'DC Jump', 'bastion')
    await page.getByRole('button', { name: 'Delete SSH user jumper', exact: true }).click()
    await confirmDialog(page, 'Delete SSH user')
    await expectToast(page, 'Another server is reached through this user. Change that route first.')
    await expectScreen(page, 'ssh-jump-user-in-use.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('button', { name: 'Delete SSH address' }).click()
    await confirmDialog(page, 'Delete SSH address')
    await expectToast(page, 'Another server is reached through this one. Change that route first.')
    await closeToasts(page)

    await openDatacenter(page, 'DC Jump')
    await page.getByRole('button', { name: 'Delete server bastion', exact: true }).click()
    await confirmDialog(page, 'Delete server')
    await expectToast(page, SERVER_IN_USE)
    await closeToasts(page)
  })

  await test.step('an identity in use cannot be deleted; unlink it and clean up', async () => {
    await openFresh(page, 'SSH identities')
    await expect(identity('shared-laptop')).toContainText('Used by 1 user')
    await page.getByRole('button', { name: 'Delete identity shared-laptop', exact: true }).click()
    await confirmDialog(page, 'Delete identity')
    await expectToast(page, 'SSH users are linked to this identity. Unlink it from them first.')
    await expectScreen(page, 'identity-in-use.png', [], { toasts: true })
    await closeToasts(page)

    await openServer(page, 'DC Jump', 'inner')
    await page.getByRole('button', { name: 'Unlink identity shared-laptop from deploy', exact: true }).click()
    await expect(sshUser(page, 'deploy')).toContainText('No shared identities.')

    await openFresh(page, 'SSH identities')
    await page.getByRole('button', { name: 'Delete identity shared-laptop', exact: true }).click()
    await expect(page.getByRole('alertdialog')).toContainText('Delete this identity?')
    await confirmDialog(page, 'Delete identity')
    await expectToast(page, 'Deleted the identity shared-laptop.')
    await remove(page, 'Delete identity shared-yubi', 'Delete identity', 'Deleted the identity shared-yubi.')
    await expect(page.getByText('No identities found.')).toBeVisible()

    // The server behind the other first.
    await deleteDatacenterWithServers(page, 'DC Jump', ['inner', 'bastion'])
    await openSection(page, 'Dashboard')
  })
})
