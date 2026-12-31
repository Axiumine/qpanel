import type { Page } from '@playwright/test'

import { admin, otherPassword } from '../support/stack.ts'
import { closeToasts, confirmDialog, expect, expectScreen, expectToast, openSection, test, toast } from '../support/test.ts'

const ISO_DEBIAN = 'Debian 13 settings'
const ISO_UBUNTU = 'Ubuntu settings'
const ISO_UBUNTU_LTS = 'Ubuntu LTS settings'

const openTab = async (page: Page, name: 'General' | 'Registrars' | 'Datacenter providers' | 'GPUs'): Promise<void> => {
  const tab = page.getByRole('navigation', { name: 'Settings sections' }).getByRole('link', { name, exact: true })

  await closeToasts(page)
  await tab.click()
  await expect(tab).toHaveAttribute('aria-current', 'page')
}

/** A square PNG of one colour, drawn by the browser: no picture file and no long literal in the source. */
const squarePng = async (page: Page): Promise<Buffer> => {
  const url = await page.evaluate(() => {
    const canvas = document.createElement('canvas')
    canvas.width = 32
    canvas.height = 32
    const context = canvas.getContext('2d') as CanvasRenderingContext2D
    context.fillStyle = '#b91c5c'
    context.fillRect(0, 0, 32, 32)

    return canvas.toDataURL('image/png')
  })

  return Buffer.from(url.slice(url.indexOf(',') + 1), 'base64')
}

test('every tab of the settings opens', async ({ signedInPage: page }) => {
  await openSection(page, 'Settings')
  await expect(page.getByRole('heading', { name: 'Settings', exact: true })).toBeVisible()
  await expect(page.getByText('No ISO images yet.')).toBeVisible()
  await expectScreen(page, 'settings-general.png')

  await openTab(page, 'Registrars')
  await expect(page.getByText('No registrars found.')).toBeVisible()
  await expectScreen(page, 'settings-registrars.png')

  await openTab(page, 'Datacenter providers')
  await expect(page.getByText('No datacenter providers found.')).toBeVisible()
  await expectScreen(page, 'settings-providers.png')

  await openTab(page, 'GPUs')
  await expect(page.getByText('No GPU models yet.')).toBeVisible()
  await expectScreen(page, 'settings-gpus.png')

  await openTab(page, 'General')
  await expect(page.getByRole('heading', { name: 'ISO images' })).toBeVisible()
})

test('ISO images are added, edited and deleted', async ({ signedInPage: page }) => {
  const images = page.getByRole('list', { name: 'ISO images' }).getByRole('listitem')
  const name = page.getByLabel('ISO image name', { exact: true })
  const file = page.getByLabel('Icon', { exact: true })
  const added = page.getByRole('group', { name: 'New ISO image' })

  await test.step('the form and what it refuses', async () => {
    await openSection(page, 'Settings')
    await expect(page.getByText('No ISO images yet.')).toBeVisible()
    await page.getByRole('button', { name: 'Add ISO image' }).click()
    await expect(added).toBeVisible()
    await expectScreen(page, 'iso-form.png')

    await page.getByRole('button', { name: 'Save new ISO image' }).click()
    await expect(page.getByText('Enter the ISO image name.')).toBeVisible()
    await expect(name).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(page, 'iso-name-missing.png')

    await file.setInputFiles({ name: 'notes.txt', mimeType: 'text/plain', buffer: Buffer.from('not an image') })
    await expect(page.getByText('The icon must be a PNG, JPEG, WebP or SVG image.')).toBeVisible()
    await expect(file).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(page, 'iso-icon-refused.png')
  })

  await test.step('one with an icon, one without', async () => {
    await file.setInputFiles({ name: 'iso.png', mimeType: 'image/png', buffer: await squarePng(page) })
    await expect(page.getByRole('img', { name: 'Icon preview' })).toBeVisible()
    await name.fill(ISO_DEBIAN)
    await expectScreen(page, 'iso-form-filled.png')
    await page.getByRole('button', { name: 'Save new ISO image' }).click()
    await expect(added).toBeHidden()
    await expect(images).toHaveCount(1)
    await expect(images.filter({ hasText: ISO_DEBIAN }).locator('img')).toBeVisible()
    await expectScreen(page, 'iso-list-one.png')

    await page.getByRole('button', { name: 'Add ISO image' }).click()
    await name.fill(ISO_UBUNTU)
    await page.getByRole('button', { name: 'Save new ISO image' }).click()
    await expect(added).toBeHidden()
    await expect(images).toHaveCount(2)
    await expectScreen(page, 'iso-list-two.png')
  })

  await test.step('a taken name is refused', async () => {
    await page.getByRole('button', { name: 'Add ISO image' }).click()
    await name.fill(ISO_DEBIAN)
    await page.getByRole('button', { name: 'Save new ISO image' }).click()
    await expectToast(page, 'There is already an ISO image of that name. Choose another name.')
    await expect(name).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(page, 'iso-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await page.getByRole('button', { name: 'Cancel ISO image form' }).click()
    await expect(added).toBeHidden()
  })

  await test.step('edit: a new name, and the removal of an icon that is called off', async () => {
    const edited = page.getByRole('group', { name: `ISO image ${ISO_UBUNTU}` })

    await page.getByRole('button', { name: `Edit ISO image ${ISO_UBUNTU}` }).click()
    await expect(name).toHaveValue(ISO_UBUNTU)
    await expectScreen(page, 'iso-edit-form.png')
    await name.fill(ISO_UBUNTU_LTS)
    await page.getByRole('button', { name: 'Save ISO image', exact: true }).click()
    await expect(edited).toBeHidden()
    await expect(images.filter({ hasText: ISO_UBUNTU_LTS })).toHaveCount(1)

    await page.getByRole('button', { name: `Edit ISO image ${ISO_DEBIAN}` }).click()
    await page.getByRole('button', { name: 'Remove icon' }).click()
    await expect(page.getByText('The icon will be removed when you save.')).toBeVisible()
    await expectScreen(page, 'iso-icon-removal.png')
    await page.getByRole('button', { name: 'Cancel ISO image form' }).click()
    await expect(images.filter({ hasText: ISO_DEBIAN }).locator('img')).toBeVisible()
  })

  await test.step('an image a server has is not deleted', async () => {
    await openSection(page, 'Datacenters')
    await page.getByRole('link', { name: 'New datacenter', exact: true }).click()
    await page.getByLabel('Name', { exact: true }).fill('ISO Datacenter')
    await page.getByLabel('Region', { exact: true }).fill('rack 2')
    await page.getByRole('button', { name: 'Save new datacenter' }).click()
    await expect(page.getByRole('heading', { name: 'ISO Datacenter' })).toBeVisible()

    await page.getByRole('button', { name: 'Add server' }).click()
    await page.getByLabel('Server name', { exact: true }).fill('iso-server')
    await page.getByLabel('CPU type', { exact: true }).selectOption('VIRTUAL')
    await page.getByLabel('ISO image', { exact: true }).selectOption({ label: ISO_DEBIAN })
    await page.getByRole('button', { name: 'Save new server' }).click()
    await expect(page.getByRole('link', { name: 'iso-server', exact: true })).toBeVisible()

    await openSection(page, 'Settings')
    await page.getByRole('button', { name: `Delete ISO image ${ISO_DEBIAN}` }).click()
    await confirmDialog(page, 'Delete ISO image')
    await expectToast(page, 'A server still has this ISO image. Give that server another one first.')
    await expect(images).toHaveCount(2)
    await expectScreen(page, 'iso-in-use.png', [], { toasts: true })

    await openSection(page, 'Datacenters')
    await page.getByRole('link', { name: 'ISO Datacenter', exact: true }).click()
    await page.getByRole('button', { name: 'Delete server iso-server' }).click()
    await confirmDialog(page, 'Delete server')
    await expect(page.getByText('No servers yet.')).toBeVisible()
    await openSection(page, 'Datacenters')
    await page.getByRole('button', { name: 'Delete datacenter ISO Datacenter' }).click()
    await confirmDialog(page, 'Delete datacenter')
    await expect(page.getByRole('link', { name: 'ISO Datacenter', exact: true })).toBeHidden()
  })

  await test.step('delete', async () => {
    await openSection(page, 'Settings')
    await expect(images).toHaveCount(2)
    await page.getByRole('button', { name: `Delete ISO image ${ISO_UBUNTU_LTS}` }).click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await expectScreen(page, 'iso-delete-dialog.png')
    await confirmDialog(page, 'Delete ISO image')
    await expectToast(page, `Deleted ${ISO_UBUNTU_LTS}.`)
    await expect(images).toHaveCount(1)
    await expectScreen(page, 'iso-deleted.png', [], { toasts: true })

    await closeToasts(page)
    await page.getByRole('button', { name: `Delete ISO image ${ISO_DEBIAN}` }).click()
    await confirmDialog(page, 'Delete ISO image')
    await expect(page.getByText('No ISO images yet.')).toBeVisible()
  })
})

const CLIENT = 'Stats Client One'
const CLIENT_ARCHIVED = 'Stats Client Archived'
const DOMAIN = 'stats-active.example.com'
const DOMAIN_EXPIRED = 'stats-expired.example.com'

/** The figure of one of the dashboard's headline cards. */
const figure = (page: Page, label: string) =>
  page
    .locator('dl > div')
    .filter({ has: page.locator('dt', { hasText: new RegExp(`^${label}$`) }) })
    .locator('dd')

const createClient = async (page: Page, legalName: string): Promise<void> => {
  await openSection(page, 'Clients')
  await page.getByRole('link', { name: 'New client', exact: true }).click()
  await page.getByLabel('Legal name', { exact: true }).fill(legalName)
  await page.getByRole('button', { name: 'Save new client' }).click()
  await expect(page.getByRole('heading', { name: legalName, exact: true })).toBeVisible()
}

const pick = async (page: Page, label: 'Registrar' | 'Client', option: string): Promise<void> => {
  const picker = page.getByRole('combobox', { name: label, exact: true })

  await picker.fill(option)
  await page.getByRole('option', { name: option, exact: true }).click()
  await expect(picker).toHaveValue(option)
}

const createDomain = async (page: Page, name: string, expiresOn: string, price: string, frequency: string): Promise<void> => {
  await openSection(page, 'Domains')
  await page.getByRole('link', { name: 'New domain', exact: true }).click()
  await page.getByLabel('Name', { exact: true }).fill(name)
  await pick(page, 'Registrar', 'Stats Registrar')
  await pick(page, 'Client', CLIENT)
  await page.getByLabel('Expires on', { exact: true }).fill(expiresOn)
  await page.getByLabel('Price (EUR)', { exact: true }).fill(price)
  await page.getByLabel('Invoiced', { exact: true }).selectOption(frequency)
  await page.getByRole('button', { name: 'Save new domain' }).click()
  await expect(page.getByRole('heading', { name, exact: true })).toBeVisible()
}

const deleteDomain = async (page: Page, name: string): Promise<void> => {
  await openSection(page, 'Domains')
  await page.getByRole('link', { name, exact: true }).click()
  await page.getByRole('button', { name: 'Delete domain', exact: true }).click()
  await confirmDialog(page, 'Delete domain')
  await expect(page.getByRole('heading', { name: 'Domains', exact: true })).toBeVisible()
}

const deleteClient = async (page: Page, legalName: string): Promise<void> => {
  await openSection(page, 'Clients')
  await page.getByLabel('Show archived').check()
  await page.getByRole('link', { name: legalName, exact: true }).click()
  await page.getByRole('button', { name: 'Delete client', exact: true }).click()
  await confirmDialog(page, 'Delete client')
  await expect(page.getByRole('heading', { name: 'Clients', exact: true })).toBeVisible()
}

test('the dashboard counts what the app keeps', async ({ signedInPage: page }) => {
  test.setTimeout(420_000)

  await test.step('an install with nothing in it', async () => {
    await openSection(page, 'Dashboard')
    await expect(figure(page, 'Active clients')).toHaveText('0')
    await expect(figure(page, 'Domains')).toHaveText('0')
    await expect(page.getByText('No client has yearly revenue yet.')).toBeVisible()
    await expectScreen(page, 'dashboard-empty.png')
  })

  await test.step('a registrar, two clients, two domains, a subdomain, a service and a datacenter', async () => {
    await openSection(page, 'Settings')
    await openTab(page, 'Registrars')
    await page.getByRole('link', { name: 'New registrar', exact: true }).click()
    await page.getByLabel('Name', { exact: true }).fill('Stats Registrar')
    await page.getByRole('button', { name: 'Save new registrar' }).click()
    await expect(page.getByRole('button', { name: 'Delete registrar Stats Registrar' })).toBeVisible()

    await createClient(page, CLIENT)
    await createClient(page, CLIENT_ARCHIVED)
    await page.getByRole('button', { name: 'Archive client', exact: true }).click()
    await expect(page.getByText(/^Archived on /)).toBeVisible()

    await createDomain(page, DOMAIN_EXPIRED, '2020-01-15', '50', 'ONE_OFF')
    await createDomain(page, DOMAIN, '2099-01-15', '120', 'ANNUAL')

    await page.getByRole('button', { name: 'Add subdomain' }).click()
    await page.getByLabel('Label', { exact: true }).fill('www')
    await page.getByRole('button', { name: 'Save new subdomain' }).click()
    await page.getByRole('button', { name: `Add service to www.${DOMAIN}` }).click()
    await page.getByRole('textbox', { name: 'Name', exact: true }).fill('Web')
    await page.getByLabel('Billed on its own').check()
    await page.getByLabel('Price (EUR)', { exact: true }).fill('10')
    await page.getByLabel('Invoiced', { exact: true }).selectOption('MONTHLY')
    await page.getByRole('button', { name: 'Save new service' }).click()
    await expect(page.getByRole('button', { name: 'Edit service Web' })).toBeVisible()

    await openSection(page, 'Datacenters')
    await page.getByRole('link', { name: 'New datacenter', exact: true }).click()
    await page.getByLabel('Name', { exact: true }).fill('Stats Datacenter')
    await page.getByLabel('Region', { exact: true }).fill('rack 1')
    await page.getByRole('button', { name: 'Save new datacenter' }).click()
    await expect(page.getByRole('heading', { name: 'Stats Datacenter' })).toBeVisible()
  })

  await test.step('the figures', async () => {
    await openSection(page, 'Dashboard')
    await expect(figure(page, 'Active clients')).toHaveText('1')
    await expect(figure(page, 'Archived clients')).toHaveText('1')
    await expect(figure(page, 'Domains')).toHaveText('2')
    await expect(figure(page, 'Subdomains')).toHaveText('1')
    await expect(figure(page, 'Services')).toHaveText('1')
    await expect(figure(page, 'Datacenters')).toHaveText('1')
    // 120 a year, and 10 a month for the service.
    await expect(figure(page, 'Yearly recurring revenue')).toHaveText('€240.00')
    await expect(figure(page, 'One-off revenue')).toHaveText('€50.00')
    await expect(page.getByRole('list', { name: 'Domains by expiry' }).getByRole('listitem').first()).toContainText('1 domain')
    await expect(page.getByRole('table', { name: 'Top clients' }).getByRole('link', { name: CLIENT })).toBeVisible()
    await expectScreen(page, 'dashboard-figures.png')
  })

  await test.step('a table of figures is filtered and sorted', async () => {
    const engines = page.getByRole('table', { name: 'Database instances by engine' })

    await engines.getByRole('button', { name: /^Engine/ }).click()
    await expect(engines.getByRole('columnheader', { name: /^Engine/ })).toHaveAttribute('aria-sort', 'ascending')
    await expect(engines.locator('tbody tr').first()).toContainText('MongoDB')
    await expectScreen(page, 'dashboard-engines-sorted.png')

    await engines.getByLabel('Filter Engine', { exact: true }).selectOption({ label: 'PostgreSQL' })
    await expect(engines.locator('tbody tr')).toHaveCount(1)
    await expectScreen(page, 'dashboard-engines-filtered.png')

    await page.getByRole('table', { name: 'Top clients' }).getByRole('link', { name: CLIENT }).click()
    await expect(page.getByRole('heading', { name: CLIENT, exact: true })).toBeVisible()
  })

  await test.step('delete it all', async () => {
    await deleteDomain(page, DOMAIN)
    await deleteDomain(page, DOMAIN_EXPIRED)
    await deleteClient(page, CLIENT)
    await deleteClient(page, CLIENT_ARCHIVED)

    await openSection(page, 'Settings')
    await openTab(page, 'Registrars')
    await page.getByRole('button', { name: 'Delete registrar Stats Registrar' }).click()
    await confirmDialog(page, 'Delete registrar')
    await expect(page.getByText('No registrars found.')).toBeVisible()

    await openSection(page, 'Datacenters')
    await page.getByRole('button', { name: 'Delete datacenter Stats Datacenter' }).click()
    await confirmDialog(page, 'Delete datacenter')
    await expect(page.getByRole('link', { name: 'Stats Datacenter', exact: true })).toBeHidden()

    await openSection(page, 'Dashboard')
    await expect(figure(page, 'Domains')).toHaveText('0')
    await expect(figure(page, 'Datacenters')).toHaveText('0')
  })
})

// A fresh page with no session: an address of no page asks for none, and no login is spent.
test('an address of no page says so', async ({ page }) => {
  await page.goto('/no-such-page')
  await expect(page.getByRole('heading', { name: 'Page not found' })).toBeVisible()
  await expect(page.getByRole('link', { name: 'Back to the dashboard' })).toHaveAttribute('href', '/')
  await expectScreen(page, 'not-found.png')
})

const PROVIDER = 'Audit Provider'
const SECRET = 'fake-pw-1'
/** With the secret's creation and removal it makes 26 events about one secret: a page of 25 and one more. */
const REVEALS = 24

/** A secret's id is new at every run, and its glyphs have other widths: it is written as zeros before a picture. */
const freezeIds = async (page: Page): Promise<void> => {
  await page.evaluate(() => {
    const walker = document.createTreeWalker(document.querySelector('main') as HTMLElement, NodeFilter.SHOW_TEXT)

    for (let node = walker.nextNode(); node !== null; node = walker.nextNode()) {
      node.nodeValue = (node.nodeValue ?? '').replace(
        /[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/g,
        '00000000-0000-0000-0000-000000000000'
      )
    }
  })
}

/** Shows the stored password and hides it again, as often as asked: each showing is one `secret_revealed` event. */
const reveal = async (page: Page, times: number): Promise<void> => {
  const show = page.getByRole('button', { name: `Show password of ${PROVIDER}` })
  const hide = page.getByRole('button', { name: `Hide password of ${PROVIDER}` })
  const ask = page.getByRole('alertdialog', { name: 'Type your password' })
  const limited = toast(page, 'Too many reveals. Wait a minute.')

  for (let done = 0; done < times; done += 1) {
    await show.click()
    await expect(hide.or(ask).or(limited).first()).toBeVisible()

    // Ten minutes after the login the service wants the password typed again.
    if (await ask.isVisible()) {
      await ask.getByLabel('Password', { exact: true }).fill(admin.password)
      await ask.getByRole('button', { name: 'Confirm password' }).click()
    } else if (await limited.isVisible()) {
      // Too many reveals in the same minute: the service's window is waited out.
      await closeToasts(page)
      await page.waitForTimeout(61_000)
      await show.click()
    }

    await hide.click()
    await expect(show).toBeVisible()
  }
}

test('the audit log filters, sorts, pages and opens its events', async ({ signedInPage: page }) => {
  test.setTimeout(420_000)

  const filters = page.getByRole('form', { name: 'Filter the audit log' })
  const table = page.getByRole('table', { name: 'Audit log events' })
  const rows = table.locator('tbody tr')
  const actions = rows.locator('td[data-label="Action"]')
  const pager = page.getByRole('navigation', { name: 'Pagination' })
  const entityId = filters.getByLabel('Entity id', { exact: true })
  const apply = filters.getByRole('button', { name: 'Apply filters' })

  await test.step('events of its own: two refused password changes and one secret, revealed often', async () => {
    await openSection(page, 'Settings')

    const password = page.getByRole('region', { name: 'Change password' })
    const current = password.getByLabel('Current password', { exact: true })

    for (let attempt = 0; attempt < 2; attempt += 1) {
      await expect(current).toHaveValue('')
      await current.fill(SECRET)
      await password.getByLabel('New password', { exact: true }).fill(otherPassword())
      await password.getByLabel('Repeat the new password', { exact: true }).fill(otherPassword())
      await password.getByRole('button', { name: 'Save new password' }).click()
      await expectToast(page, 'The current password is not correct. Type it again.')
      await expect(current).toHaveAttribute('aria-invalid', 'true')
      await closeToasts(page)
    }

    await openTab(page, 'Datacenter providers')
    await page.getByRole('link', { name: 'New datacenter provider', exact: true }).click()
    await page.getByLabel('Name', { exact: true }).fill(PROVIDER)
    await page.getByLabel('Password', { exact: true }).fill(SECRET)
    await page.getByRole('button', { name: 'Save new datacenter provider' }).click()
    await reveal(page, REVEALS)
    await page.getByRole('button', { name: `Delete datacenter provider ${PROVIDER}` }).click()
    await confirmDialog(page, 'Delete datacenter provider')
    await expect(page.getByText('No datacenter providers found.')).toBeVisible()
  })

  let secretId = ''

  await test.step('the whole log, newest first', async () => {
    await openSection(page, 'Audit log')
    await expect(page.getByRole('heading', { name: 'Audit log' })).toBeVisible()
    await expect(filters.getByRole('switch', { name: 'secret_removed' })).toBeVisible()
    await expect(rows).toHaveCount(25)
    await expect(actions.first()).toHaveText('secret_removed')
    // Read before the ids are written over for the picture.
    secretId = (await rows.first().locator('td[data-label="About"]').innerText()).replace('secret ', '').trim()
    await freezeIds(page)
    // The install is this test's own, so are the events and their order. Their times are masked.
    await expectScreen(page, 'audit-all.png')
  })

  await test.step('the events of one secret, in two pages', async () => {
    await filters.getByLabel('Entity type', { exact: true }).fill('secret')
    await entityId.fill(secretId)
    await apply.click()
    await expect(pager).toContainText('1–25 of 26')
    await expect(rows).toHaveCount(25)
    await freezeIds(page)
    await expectScreen(page, 'audit-entity-page-1.png', [entityId])

    await pager.getByRole('button', { name: 'Next page' }).click()
    await expect(pager).toContainText('26–26 of 26')
    await expect(actions).toHaveText(['secret_created'])
    await rows.first().getByRole('button', { name: /^Show details/ }).click()
    await expect(page.getByText('datacenter_provider.password')).toBeVisible()
    await freezeIds(page)
    await expectScreen(page, 'audit-entity-page-2-details.png', [entityId])

    await pager.getByRole('button', { name: 'Previous page' }).click()
    await expect(pager).toContainText('1–25 of 26')
  })

  await test.step('sort by action, both ways', async () => {
    const header = table.getByRole('columnheader', { name: /^Action/ })
    const sort = header.getByRole('button')

    await sort.click()
    await expect(header).toHaveAttribute('aria-sort', 'ascending')
    await expect(actions.first()).toHaveText('secret_created')
    await freezeIds(page)
    await expectScreen(page, 'audit-sorted-ascending.png', [entityId])

    await sort.click()
    await expect(header).toHaveAttribute('aria-sort', 'descending')
    await expect(actions.first()).toHaveText('secret_revealed')

    // The third press gives the default order back.
    await sort.click()
    await expect(header).not.toHaveAttribute('aria-sort')
    await expect(actions.first()).toHaveText('secret_removed')
  })

  await test.step('a column filter', async () => {
    const column = table.getByLabel('Filter Action', { exact: true })

    await column.fill('created')
    await expect(pager).toContainText('1–1 of 1')
    await expect(actions).toHaveText(['secret_created'])
    await freezeIds(page)
    await expectScreen(page, 'audit-column-filtered.png', [entityId])
    await column.fill('')
    await expect(pager).toContainText('1–25 of 26')
  })

  await test.step('a range of days: reversed, then one with nothing', async () => {
    const from = filters.getByLabel('From (UTC)', { exact: true })
    const to = filters.getByLabel('To (UTC)', { exact: true })

    await from.fill('2000-01-02')
    await to.fill('2000-01-01')
    await apply.click()
    await expect(page.getByText('The first day cannot be after the last day.')).toBeVisible()
    await expect(from).toHaveAttribute('aria-invalid', 'true')
    await expect(to).toHaveAttribute('aria-invalid', 'true')
    await freezeIds(page)
    await expectScreen(page, 'audit-range-refused.png', [entityId])

    await from.fill('2000-01-01')
    await to.fill('2000-01-02')
    await apply.click()
    await expect(page.getByText('No events found.')).toBeVisible()
    await expectScreen(page, 'audit-no-events.png', [entityId])
  })

  await test.step('filter by action, and open an event', async () => {
    await filters.getByRole('button', { name: 'Clear filters' }).click()
    await expect(rows).toHaveCount(25)
    await filters.getByRole('switch', { name: 'admin_setup' }).check()
    await filters.getByRole('switch', { name: 'password_change_refused' }).check()
    await apply.click()
    // The setup of the install happens once, and only this file has had a password refused so far.
    await expect(pager).toContainText('1–3 of 3')
    await expect(actions).toHaveText(['password_change_refused', 'password_change_refused', 'admin_setup'])
    await expectScreen(page, 'audit-actions.png')

    await rows.first().getByRole('button', { name: /^Show details/ }).click()
    await expect(page.getByText('wrong_password')).toBeVisible()
    await expectScreen(page, 'audit-details.png', [page.getByText(/^User agent: /)])
    await rows.first().getByRole('button', { name: /^Hide details/ }).click()
    await expect(page.getByText('wrong_password')).toBeHidden()

    await filters.getByRole('button', { name: 'Clear filters' }).click()
    await expect(rows).toHaveCount(25)
  })
})
