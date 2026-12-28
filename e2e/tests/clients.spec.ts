import { readFile } from 'node:fs/promises'

import type { Page } from '@playwright/test'

import { admin, runDomainReminders, sentMails } from '../support/stack.ts'
import { closeToasts, confirmDialog, expect, expectScreen, expectToast, openSection, test } from '../support/test.ts'

// Each test makes what it needs, with names of its own, and deletes it before it ends: every list is its own.

/** An 8x8 blue PNG: a registrar icon. */
const PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR42mOQz3+NFTEMLQkAoOReQRXd2UEAAAAASUVORK5CYII=',
  'base64'
)

/** Through the dashboard: a link to the page that is already open keeps its search, filters and open forms. */
const goTo = async (page: Page, section: 'Clients' | 'Domains' | 'Settings'): Promise<void> => {
  await openSection(page, 'Dashboard')
  await openSection(page, section)
}

const heading = (page: Page, name: string) => page.getByRole('heading', { name, exact: true })

const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true })

const link = (page: Page, name: string) => page.getByRole('link', { name, exact: true })

const field = (page: Page, label: string) => page.getByLabel(label, { exact: true })

const table = (page: Page, name: string) => page.getByRole('table', { name, exact: true })

const rows = (page: Page, name: string) => table(page, name).locator('tbody tr')

const expectInvalid = async (page: Page, ...labels: string[]): Promise<void> => {
  for (const label of labels) await expect(field(page, label)).toHaveAttribute('aria-invalid', 'true')
}

const search = async (page: Page, label: string, term: string): Promise<void> => {
  await page.getByRole('searchbox', { name: label, exact: true }).fill(term)
  await button(page, `${label} now`).click()
}

/** Chooses an entry of a picker that searches as it is typed in. */
const pick = async (page: Page, label: string, option: string): Promise<void> => {
  await page.getByRole('combobox', { name: label, exact: true }).fill(option)
  await page.getByRole('option', { name: option, exact: true }).click()
}

const exportCsv = async (page: Page, name: string): Promise<{ name: string; text: string }> => {
  const download = page.waitForEvent('download')
  await button(page, name).click()
  const file = await download

  return { name: file.suggestedFilename(), text: await readFile(await file.path(), 'utf8') }
}

const openRegistrars = async (page: Page): Promise<void> => {
  await goTo(page, 'Settings')
  await page.getByRole('navigation', { name: 'Settings sections' }).getByRole('link', { name: 'Registrars' }).click()
  await expect(heading(page, 'Registrars')).toBeVisible()
}

const createRegistrar = async (page: Page, name: string): Promise<void> => {
  await openRegistrars(page)
  await link(page, 'New registrar').click()
  await field(page, 'Name').fill(name)
  await button(page, 'Save new registrar').click()
  await expect(button(page, `Delete registrar ${name}`)).toBeVisible()
}

const deleteRegistrar = async (page: Page, name: string): Promise<void> => {
  await openRegistrars(page)
  await button(page, `Delete registrar ${name}`).click()
  await confirmDialog(page, 'Delete registrar')
  await expectToast(page, `Deleted ${name}.`)
  await expect(button(page, `Delete registrar ${name}`)).toBeHidden()
}

const createClient = async (page: Page, fields: Record<string, string> & { 'Legal name': string }): Promise<void> => {
  await goTo(page, 'Clients')
  await link(page, 'New client').click()
  for (const [label, value] of Object.entries(fields)) await field(page, label).fill(value)
  await button(page, 'Save new client').click()
  await expect(heading(page, fields['Legal name'])).toBeVisible()
}

const openClient = async (page: Page, name: string): Promise<void> => {
  await goTo(page, 'Clients')
  await table(page, 'Clients').getByRole('link', { name, exact: true }).click()
  await expect(heading(page, name)).toBeVisible()
}

const openClientFromArchived = async (page: Page, name: string): Promise<void> => {
  await goTo(page, 'Clients')
  await field(page, 'Show archived').check()
  await table(page, 'Clients').getByRole('link', { name, exact: true }).click()
  await expect(heading(page, name)).toBeVisible()
}

const deleteClient = async (page: Page, name: string): Promise<void> => {
  await openClient(page, name)
  await button(page, 'Delete client').click()
  await confirmDialog(page, 'Delete client')
  await expect(heading(page, 'Clients')).toBeVisible()
  await expect(link(page, name)).toBeHidden()
}

interface NewDomain {
  name: string
  registrar: string
  client: string
  expiresOn: string
  price: string
}

const createDomain = async (page: Page, domain: NewDomain): Promise<void> => {
  await goTo(page, 'Domains')
  await link(page, 'New domain').click()
  await field(page, 'Name').fill(domain.name)
  await pick(page, 'Registrar', domain.registrar)
  await pick(page, 'Client', domain.client)
  await field(page, 'Expires on').fill(domain.expiresOn)
  await field(page, 'Price (EUR)').fill(domain.price)
  await button(page, 'Save new domain').click()
  await expect(heading(page, domain.name)).toBeVisible()
}

const openDomain = async (page: Page, name: string): Promise<void> => {
  await goTo(page, 'Domains')
  await table(page, 'Domains').getByRole('link', { name, exact: true }).click()
  await expect(heading(page, name)).toBeVisible()
}

const deleteDomain = async (page: Page, name: string): Promise<void> => {
  await openDomain(page, name)
  await button(page, 'Delete domain').click()
  await confirmDialog(page, 'Delete domain')
  await expect(heading(page, 'Domains')).toBeVisible()
  await expect(link(page, name)).toBeHidden()
}

/** A subdomain that starts with one service, on the domain page that is open. */
const addSubdomain = async (page: Page, label: string, service: string): Promise<void> => {
  await button(page, 'Add subdomain').click()
  const form = page.getByRole('group', { name: 'New subdomain' })
  await form.getByLabel('Label', { exact: true }).fill(label)
  await form.getByRole('button', { name: 'Add a service' }).click()
  await form.getByLabel('Name', { exact: true }).fill(service)
  await form.getByRole('button', { name: 'Save this service' }).click()
  await form.getByRole('button', { name: 'Save new subdomain' }).click()
  await expect(form).toBeHidden()
}

/** Shows a stored secret. The service asks for the password again when it was typed more than ten minutes ago. */
const reveal = async (page: Page, owner: string, value: string): Promise<void> => {
  await button(page, `Show secret of ${owner}`).click()

  const shown = page.getByRole('group', { name: `Secret of ${owner}`, exact: true }).getByText(value, { exact: true })
  const ask = page.getByRole('alertdialog')
  await expect(shown.or(ask)).toBeVisible()

  if (await ask.isVisible()) {
    await ask.getByLabel('Password', { exact: true }).fill(admin.password)
    await ask.getByRole('button', { name: 'Confirm password' }).click()
    await expect(ask).toBeHidden()
  }

  await expect(shown).toBeVisible()
}

const expectClipboard = async (page: Page, text: string): Promise<void> => {
  await expect.poll(() => page.evaluate(() => navigator.clipboard.readText())).toBe(text)
}

test('registrars are added with an icon, searched, sorted, edited and deleted', async ({ signedInPage: page }) => {
  await test.step('the empty list', async () => {
    await openRegistrars(page)
    await expect(page.getByText('No registrars found.')).toBeVisible()
    await expectScreen(page, 'registrar-list-empty.png')
  })

  await test.step('a form that is refused', async () => {
    await link(page, 'New registrar').click()
    await expect(heading(page, 'New registrar')).toBeVisible()
    await field(page, 'Website').fill('ftp://example.com')
    await field(page, 'Icon').setInputFiles({ name: 'notes.txt', mimeType: 'text/plain', buffer: Buffer.from('no image') })
    await expect(page.getByText('The icon must be a PNG, JPEG, WebP or SVG image.')).toBeVisible()
    await button(page, 'Save new registrar').click()
    await expect(page.getByText('Enter the registrar name.')).toBeVisible()
    await expect(page.getByText('Enter an address that starts with http:// or https://.')).toBeVisible()
    await expectInvalid(page, 'Name', 'Website', 'Icon')
    await expectScreen(page, 'registrar-form-refused.png')
  })

  await test.step('two registrars, one with an icon', async () => {
    await field(page, 'Name').fill('Reg Alpha')
    await field(page, 'Website').fill('https://alpha.example.com')
    await field(page, 'Icon').setInputFiles({ name: 'icon.png', mimeType: 'image/png', buffer: PNG })
    await expect(page.getByRole('img', { name: 'Icon preview' })).toBeVisible()
    await button(page, 'Save new registrar').click()
    await expect(rows(page, 'Registrars')).toHaveCount(1)
    await createRegistrar(page, 'Reg Beta')
    await expect(rows(page, 'Registrars')).toContainText(['Reg Alpha', 'Reg Beta'])
    await expect(rows(page, 'Registrars').first().locator('img')).toBeVisible()
    await expectScreen(page, 'registrar-list.png')
  })

  await test.step('a name that is taken', async () => {
    await link(page, 'New registrar').click()
    await field(page, 'Name').fill('Reg Alpha')
    await button(page, 'Save new registrar').click()
    await expectToast(page, 'A registrar with this name already exists. Choose another name.')
    await expectInvalid(page, 'Name')
    await expectScreen(page, 'registrar-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await link(page, 'Cancel registrar form').click()
    await expect(heading(page, 'Registrars')).toBeVisible()
  })

  await test.step('search, column filter and sort', async () => {
    await search(page, 'Search registrars', 'beta')
    await expect(rows(page, 'Registrars')).toHaveCount(1)
    await expect(rows(page, 'Registrars')).toContainText(['Reg Beta'])
    await search(page, 'Search registrars', '')
    await expect(rows(page, 'Registrars')).toHaveCount(2)

    const website = table(page, 'Registrars').getByRole('textbox', { name: 'Filter Website' })
    await website.fill('alpha')
    await expect(rows(page, 'Registrars')).toHaveCount(1)
    await website.fill('')
    await expect(rows(page, 'Registrars')).toHaveCount(2)

    const name = table(page, 'Registrars').getByRole('button', { name: /^Name/ })
    await name.click()
    await expect(table(page, 'Registrars').getByRole('columnheader', { name: /^Name/ })).toHaveAttribute(
      'aria-sort',
      'ascending'
    )
    await name.click()
    await expect(rows(page, 'Registrars')).toContainText(['Reg Beta', 'Reg Alpha'])
  })

  await test.step('edit: a new name, the icon removed', async () => {
    await link(page, 'Edit registrar Reg Alpha').click()
    await expect(field(page, 'Name')).toHaveValue('Reg Alpha')
    await expect(page.getByRole('img', { name: 'Icon preview' })).toBeVisible()
    await expectScreen(page, 'registrar-edit-form.png')
    await button(page, 'Remove icon').click()
    await expect(page.getByText('The icon will be removed when you save.')).toBeVisible()
    await field(page, 'Name').fill('Reg Gamma')
    await button(page, 'Save registrar').click()
    await expect(rows(page, 'Registrars')).toContainText(['Reg Beta', 'Reg Gamma'])
    await expect(table(page, 'Registrars').locator('img')).toHaveCount(0)
  })

  await test.step('delete both', async () => {
    await button(page, 'Delete registrar Reg Beta').click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await expectScreen(page, 'registrar-delete-confirm.png')
    await confirmDialog(page, 'Delete registrar')
    await expectToast(page, 'Deleted Reg Beta.')
    await deleteRegistrar(page, 'Reg Gamma')
    await expect(page.getByText('No registrars found.')).toBeVisible()
  })
})

test('a client is created, edited, annotated and deleted', async ({ signedInPage: page }) => {
  const notes = page.getByRole('list', { name: 'Client notes' })

  await test.step('the empty list and a refused form', async () => {
    await goTo(page, 'Clients')
    await expect(page.getByText('No clients found.')).toBeVisible()
    await expectScreen(page, 'client-list-empty.png')
    await link(page, 'New client').click()
    await expect(heading(page, 'New client')).toBeVisible()
    await field(page, 'Email').fill('not-an-email')
    await field(page, 'Country code').fill('ITA')
    await field(page, 'IBAN').fill('IT00')
    await button(page, 'Save new client').click()
    await expect(page.getByText('Enter the legal name.')).toBeVisible()
    await expect(page.getByText('Enter a valid email address.')).toBeVisible()
    await expect(page.getByText('Enter a two-letter country code, such as IT.')).toBeVisible()
    await expect(page.getByText('Enter a valid IBAN.')).toBeVisible()
    await expectInvalid(page, 'Legal name', 'Email', 'Country code', 'IBAN')
    await expectScreen(page, 'client-form-refused.png')
  })

  await test.step('warnings on Italian codes', async () => {
    await field(page, 'Legal name').fill('Aurora Works Srl')
    await field(page, 'Email').fill('info@aurora.example.test')
    await field(page, 'Country code').fill('IT')
    await field(page, 'IBAN').fill('DE89370400440532013000')
    await field(page, 'VAT number').fill('123')
    await field(page, 'Tax code').fill('ABC')
    await field(page, 'SDI code').fill('AB')
    await expect(page.getByText(/not a valid Italian VAT number/)).toBeVisible()
    await expect(page.getByText(/not a valid Italian tax code/)).toBeVisible()
    await expect(page.getByText(/not a 7-character SDI code/)).toBeVisible()
    await expectScreen(page, 'client-form-warnings.png')
    for (const label of ['VAT number', 'Tax code', 'SDI code']) await field(page, label).fill('')
  })

  await test.step('save, and the detail page', async () => {
    await field(page, 'Trading name').fill('Aurora')
    await field(page, 'Address').fill('Via Roma 1')
    await field(page, 'City').fill('Rome')
    await field(page, 'Province').fill('RM')
    await field(page, 'Contact name').fill('Dana Example')
    await button(page, 'Save new client').click()
    await expect(heading(page, 'Aurora Works Srl')).toBeVisible()
    await expect(page.getByRole('region', { name: 'Address' })).toContainText('Rome')
    await expect(page.getByRole('region', { name: 'Billing' })).toContainText('DE89370400440532013000')
    await expect(page.getByText('No domains.')).toBeVisible()
    await expect(page.getByText('No notes yet.')).toBeVisible()
    await expectScreen(page, 'client-detail.png')
  })

  await test.step('edit', async () => {
    await link(page, 'Edit client').click()
    await expect(heading(page, 'Edit client')).toBeVisible()
    await expect(field(page, 'City')).toHaveValue('Rome')
    await field(page, 'City').fill('Milan')
    await button(page, 'Save client').click()
    await expect(page.getByRole('region', { name: 'Address' })).toContainText('Milan')
  })

  await test.step('add a note', async () => {
    await button(page, 'Save new note').click()
    await expect(page.getByText('Write something first.')).toBeVisible()
    await expectInvalid(page, 'New note')
    await expectScreen(page, 'client-note-refused.png')
    await field(page, 'New note').fill('Call back about the renewal.')
    await button(page, 'Save new note').click()
    await expect(notes).toContainText('Call back about the renewal.')
    await expect(field(page, 'New note')).toHaveValue('')
    await expectScreen(page, 'client-note-added.png')
  })

  // A note's buttons are named with the moment it was written.
  await test.step('edit the note', async () => {
    await page.getByRole('button', { name: /^Edit note of/ }).click()
    await expect(field(page, 'Note')).toHaveValue('Call back about the renewal.')
    await expectScreen(page, 'client-note-edit.png')
    await field(page, 'Note').fill('Renewal agreed by phone.')
    await button(page, 'Save note').click()
    await expect(notes).toContainText('Renewal agreed by phone.')
  })

  await test.step('delete the note', async () => {
    await page.getByRole('button', { name: /^Delete note of/ }).click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await confirmDialog(page, 'Delete note')
    await expect(page.getByText('No notes yet.')).toBeVisible()
  })

  await test.step('delete the client', async () => {
    await button(page, 'Delete client').click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await expectScreen(page, 'client-delete-confirm.png')
    await confirmDialog(page, 'Delete client')
    await expect(heading(page, 'Clients')).toBeVisible()
    await expect(page.getByText('No clients found.')).toBeVisible()
  })
})

test('the clients list is searched, filtered, sorted, archived and exported', async ({ signedInPage: page }) => {
  const list = rows(page, 'Clients')

  await createClient(page, { 'Legal name': 'List Birch Ltd', 'Trading name': 'Birch', City: 'Naples' })
  await createClient(page, { 'Legal name': 'List Cedar Ltd', 'Trading name': 'Cedar', City: 'Bologna' })
  await createClient(page, {
    'Legal name': 'List Alder Ltd',
    'Trading name': 'Alder',
    City: 'Turin',
    Email: 'alder@example.test'
  })

  await test.step('by legal name at first', async () => {
    await goTo(page, 'Clients')
    await expect(list).toContainText(['List Alder Ltd', 'List Birch Ltd', 'List Cedar Ltd'])
    await expect(page.getByText('1–3 of 3')).toBeVisible()
    await expectScreen(page, 'client-list.png')
  })

  await test.step('sort by city, then by name too', async () => {
    const city = table(page, 'Clients').getByRole('button', { name: /^City/ })
    await city.click()
    await expect(list).toContainText(['List Cedar Ltd', 'List Birch Ltd', 'List Alder Ltd'])
    await city.click()
    await expect(list).toContainText(['List Alder Ltd', 'List Birch Ltd', 'List Cedar Ltd'])
    await table(page, 'Clients')
      .getByRole('button', { name: /^Legal name/ })
      .click({ modifiers: ['Shift'] })
    await expect(table(page, 'Clients').getByRole('button', { name: /priority 2 of 2/ })).toBeVisible()
    await expect(list).toContainText(['List Alder Ltd', 'List Birch Ltd', 'List Cedar Ltd'])
    await expectScreen(page, 'client-list-sorted.png')
  })

  await test.step('a column filter and the search', async () => {
    const city = table(page, 'Clients').getByRole('textbox', { name: 'Filter City' })
    await city.fill('Turin')
    await expect(list).toHaveCount(1)
    await expect(list).toContainText(['List Alder Ltd'])
    await expectScreen(page, 'client-list-filtered.png')
    await city.fill('')
    await expect(list).toHaveCount(3)

    await search(page, 'Search clients', 'birch')
    await expect(list).toHaveCount(1)
    await expect(list).toContainText(['List Birch Ltd'])
    await search(page, 'Search clients', 'nothing-like-this')
    await expect(page.getByText('No clients found.')).toBeVisible()
  })

  await test.step('archive a client', async () => {
    await openClient(page, 'List Cedar Ltd')
    await button(page, 'Archive client').click()
    await expect(button(page, 'Unarchive client')).toBeVisible()
    await expect(page.getByText(/^Archived on /)).toBeVisible()
    await expectScreen(page, 'client-archived.png')
  })

  await test.step('an archived client is listed only when asked for', async () => {
    await goTo(page, 'Clients')
    await expect(list).toHaveCount(2)
    await field(page, 'Show archived').check()
    await expect(list).toHaveCount(3)
    await expect(list.filter({ hasText: 'List Cedar Ltd' })).toContainText('Archived')
    await expectScreen(page, 'client-list-archived.png')

    const status = table(page, 'Clients').getByRole('combobox', { name: 'Filter Status' })
    await status.selectOption('archived')
    await expect(list).toHaveCount(1)
    await expect(list).toContainText(['List Cedar Ltd'])
    await status.selectOption('')
    await expect(list).toHaveCount(3)
  })

  await test.step('export as CSV', async () => {
    const csv = await exportCsv(page, 'Export clients as CSV')
    expect(csv.name).toMatch(/^clients-\d{4}-\d{2}-\d{2}\.csv$/)
    expect(csv.text).toContain('"Legal name","Trading name","VAT number"')
    expect(csv.text).toContain('"Archived on","Created on"')
    expect(csv.text).toContain('"List Alder Ltd","Alder",')
    expect(csv.text).toContain('"List Birch Ltd","Birch",')
    expect(csv.text).toContain('"List Cedar Ltd","Cedar",')
    await expectToast(page, 'CSV file saved.')
  })

  await test.step('unarchive, then delete all three', async () => {
    await openClientFromArchived(page, 'List Cedar Ltd')
    await button(page, 'Unarchive client').click()
    await expect(button(page, 'Archive client')).toBeVisible()
    await expect(page.getByText(/^Archived on /)).toBeHidden()
    for (const name of ['List Alder Ltd', 'List Birch Ltd', 'List Cedar Ltd']) await deleteClient(page, name)
    await expect(page.getByText('No clients found.')).toBeVisible()
  })
})

test('a domain is created and edited, and holds back its client and registrar', async ({ signedInPage: page }) => {
  const details = page.getByRole('region', { name: 'Details' })

  await createRegistrar(page, 'Dom Registrar')
  await createClient(page, { 'Legal name': 'Dom Holder Srl' })

  await test.step('the empty list and a refused form', async () => {
    await goTo(page, 'Domains')
    await expect(page.getByText('No domains found.')).toBeVisible()
    await expectScreen(page, 'domain-list-empty.png')
    await link(page, 'New domain').click()
    await expect(heading(page, 'New domain')).toBeVisible()
    await button(page, 'Save new domain').click()
    await expect(page.getByText('Enter the domain name.')).toBeVisible()
    await expect(page.getByText('Choose the registrar.')).toBeVisible()
    await expect(page.getByText('Choose the client.')).toBeVisible()
    await expect(page.getByText('Enter the expiry date.')).toBeVisible()
    await expect(page.getByText('Enter the price in euro, such as 12.50.')).toBeVisible()
    await expectInvalid(page, 'Name', 'Expires on', 'Price (EUR)')
    await expect(page.getByRole('combobox', { name: 'Registrar', exact: true })).toHaveAttribute('aria-invalid', 'true')
    await expect(page.getByRole('combobox', { name: 'Client', exact: true })).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(page, 'domain-form-refused.png')
  })

  await test.step('pick the registrar and the client, and save', async () => {
    await field(page, 'Name').fill('alpha-dom.example.test')
    await page.getByRole('combobox', { name: 'Registrar', exact: true }).click()
    await expect(page.getByRole('option', { name: 'Dom Registrar', exact: true })).toBeVisible()
    await expectScreen(page, 'domain-registrar-picker.png')
    await page.getByRole('option', { name: 'Dom Registrar', exact: true }).click()
    await pick(page, 'Client', 'Dom Holder Srl')
    await field(page, 'Expires on').fill('2099-01-15')
    await field(page, 'Price (EUR)').fill('120')
    await field(page, 'Renews automatically').check()
    await field(page, 'Notes').fill('Paid by bank transfer.')
    await button(page, 'Save new domain').click()
    await expect(heading(page, 'alpha-dom.example.test')).toBeVisible()
    await expect(details).toContainText('Dom Registrar')
    await expect(details).toContainText('€120.00 annual')
    await expect(details).toContainText('Yes')
    await expect(page.getByText('No subdomains yet.')).toBeVisible()
    await expectScreen(page, 'domain-detail.png')
  })

  await test.step('a name that is taken', async () => {
    await goTo(page, 'Domains')
    await link(page, 'New domain').click()
    await field(page, 'Name').fill('alpha-dom.example.test')
    await pick(page, 'Registrar', 'Dom Registrar')
    await pick(page, 'Client', 'Dom Holder Srl')
    await field(page, 'Expires on').fill('2099-01-15')
    await field(page, 'Price (EUR)').fill('10')
    await button(page, 'Save new domain').click()
    await expectToast(page, 'A domain with this name already exists. Choose another name.')
    await expectInvalid(page, 'Name')
    await expectScreen(page, 'domain-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await link(page, 'Cancel domain form').click()
    await expect(heading(page, 'Domains')).toBeVisible()
  })

  await test.step('edit', async () => {
    await openDomain(page, 'alpha-dom.example.test')
    await link(page, 'Edit domain').click()
    await expect(field(page, 'Price (EUR)')).toHaveValue('120.00')
    await field(page, 'Price (EUR)').fill('15')
    await field(page, 'Invoiced').selectOption('MONTHLY')
    await button(page, 'Save domain').click()
    await expect(details).toContainText('€15.00 monthly')
  })

  await test.step('a client that holds a domain is not deleted', async () => {
    await details.getByRole('link', { name: 'Dom Holder Srl' }).click()
    await expect(page.getByRole('list', { name: 'Client domains' })).toContainText('alpha-dom.example.test')
    await expectScreen(page, 'client-with-domain.png')
    await button(page, 'Delete client').click()
    await confirmDialog(page, 'Delete client')
    await expectToast(page, 'This client holds domains: archive it instead.')
    await expect(button(page, 'Archive client instead')).toBeVisible()
    await expectScreen(page, 'client-delete-refused.png', [], { toasts: true })
    await button(page, 'Archive client instead').click()
    await expect(button(page, 'Unarchive client')).toBeVisible()
  })

  await test.step('an archived client takes no new domain', async () => {
    await goTo(page, 'Domains')
    await link(page, 'New domain').click()
    await page.getByRole('combobox', { name: 'Client', exact: true }).click()
    await expect(page.getByText('Nothing matches.')).toBeVisible()
    await link(page, 'Cancel domain form').click()
    await table(page, 'Domains').getByRole('link', { name: 'Dom Holder Srl' }).click()
    await button(page, 'Unarchive client').click()
    await expect(button(page, 'Archive client')).toBeVisible()
  })

  await test.step('a registrar with a domain is not deleted', async () => {
    await openRegistrars(page)
    await button(page, 'Delete registrar Dom Registrar').click()
    await confirmDialog(page, 'Delete registrar')
    await expectToast(page, 'This registrar still has domains. Move or delete them first.')
    await expect(rows(page, 'Registrars')).toHaveCount(1)
    await expectScreen(page, 'registrar-delete-refused.png', [], { toasts: true })
  })

  await test.step('delete the domain, then its registrar and client', async () => {
    await openDomain(page, 'alpha-dom.example.test')
    await button(page, 'Delete domain').click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await expectScreen(page, 'domain-delete-confirm.png')
    await confirmDialog(page, 'Delete domain')
    await expect(page.getByText('No domains found.')).toBeVisible()
    await deleteRegistrar(page, 'Dom Registrar')
    await deleteClient(page, 'Dom Holder Srl')
  })
})

test('a LAN website is added from the domains page, listed apart from the domains, and holds a subdomain', async ({
  signedInPage: page
}) => {
  const websites = rows(page, 'LAN websites')
  const name = 'intranet.example.lan'

  await createClient(page, { 'Legal name': 'Lan Holder Srl' })

  await test.step('none at first, and a form that asks for a name alone', async () => {
    await goTo(page, 'Domains')
    await expect(page.getByText('No LAN websites yet.')).toBeVisible()
    await link(page, 'New LAN website').click()
    await expect(heading(page, 'New LAN website')).toBeVisible()
    await button(page, 'Save new LAN website').click()
    await expect(page.getByText('Enter the name.')).toBeVisible()
    await expectInvalid(page, 'Name')
    await expectScreen(page, 'lan-website-form-refused.png')
  })

  await test.step('saved with no client, and listed in its own table', async () => {
    await field(page, 'Name').fill(name)
    await button(page, 'Save new LAN website').click()
    await expect(heading(page, name)).toBeVisible()
    await expect(page.getByText('LAN website', { exact: true })).toBeVisible()
    await expect(page.getByRole('region', { name: 'Details' })).not.toContainText('Registrar')
    await expectScreen(page, 'lan-website-detail.png')
    await goTo(page, 'Domains')
    await expect(websites).toContainText([name])
    await expect(page.getByText('No domains found.')).toBeVisible()
    await expectScreen(page, 'lan-website-list.png')
  })

  await test.step('it takes a subdomain with a service that is not invoiced', async () => {
    await table(page, 'LAN websites').getByRole('link', { name, exact: true }).click()
    await button(page, 'Add subdomain').click()
    const form = page.getByRole('group', { name: 'New subdomain' })
    await field(page, 'Label').fill('www')
    await form.getByRole('button', { name: 'Add a service' }).click()
    await expect(form.getByLabel('Port', { exact: true })).toBeVisible()
    await expect(form.getByLabel('Billed on its own')).toBeHidden()
    await form.getByLabel('Name', { exact: true }).fill('web')
    await form.getByRole('button', { name: 'Save this service' }).click()
    await form.getByRole('button', { name: 'Save new subdomain' }).click()
    await expect(heading(page, `www.${name}`)).toBeVisible()
  })

  await test.step('given to a client, whose page lists it apart from its domains', async () => {
    await link(page, 'Edit LAN website').click()
    await pick(page, 'Client', 'Lan Holder Srl')
    await button(page, 'Save LAN website').click()
    await page.getByRole('region', { name: 'Details' }).getByRole('link', { name: 'Lan Holder Srl' }).click()
    await expect(page.getByRole('list', { name: 'Client LAN websites' })).toContainText(name)
    await expect(page.getByText('No domains.')).toBeVisible()
  })

  await test.step('delete it, then its client', async () => {
    await goTo(page, 'Domains')
    await table(page, 'LAN websites').getByRole('link', { name, exact: true }).click()
    await button(page, 'Delete LAN website').click()
    await confirmDialog(page, 'Delete LAN website')
    await expect(page.getByText('No LAN websites yet.')).toBeVisible()
    await deleteClient(page, 'Lan Holder Srl')
  })
})

test('the domains list is searched, filtered, sorted and exported', async ({ signedInPage: page }) => {
  const list = rows(page, 'Domains')
  const registrar = 'Find Registrar'
  const north = 'Find North Srl'
  const south = 'Find South Srl'

  await createRegistrar(page, registrar)
  await createClient(page, { 'Legal name': north })
  await createClient(page, { 'Legal name': south })
  await createDomain(page, { name: 'amber.example.test', registrar, client: north, expiresOn: '2020-01-15', price: '10' })
  await createDomain(page, { name: 'birch.example.test', registrar, client: south, expiresOn: '2099-01-15', price: '250' })
  await createDomain(page, { name: 'zürich.example.test', registrar, client: north, expiresOn: '2099-06-20', price: '0' })

  await test.step('by name at first', async () => {
    await goTo(page, 'Domains')
    await expect(list).toContainText(['amber.example.test', 'birch.example.test', 'zürich.example.test'])
    await expect(list.first()).toContainText(/Expired [\d,]+ days ago/)
    await expect(list.last()).toContainText('Free')
    await expectScreen(page, 'domain-list.png')
  })

  await test.step('sort by price, highest first', async () => {
    const price = table(page, 'Domains').getByRole('button', { name: /^Price/ })
    await price.click()
    await expect(list).toContainText(['zürich.example.test', 'amber.example.test', 'birch.example.test'])
    await price.click()
    await expect(list).toContainText(['birch.example.test', 'amber.example.test', 'zürich.example.test'])
    await expectScreen(page, 'domain-list-sorted.png')
  })

  await test.step('a column filter and the search', async () => {
    const client = table(page, 'Domains').getByRole('textbox', { name: 'Filter Client' })
    await client.fill('South')
    await expect(list).toHaveCount(1)
    await expect(list).toContainText(['birch.example.test'])
    await client.fill('')
    await expect(list).toHaveCount(3)

    await search(page, 'Search domains', 'amber')
    await expect(list).toHaveCount(1)
    await search(page, 'Search domains', '')
    await expect(list).toHaveCount(3)
  })

  await test.step('the client and registrar pickers', async () => {
    await pick(page, 'Client', north)
    await expect(list).toHaveCount(2)
    await pick(page, 'Registrar', registrar)
    await expect(list).toHaveCount(2)
    await page.getByRole('combobox', { name: 'Client', exact: true }).click()
    await page.getByRole('option', { name: 'All clients', exact: true }).click()
    await expect(list).toHaveCount(3)
  })

  await test.step('expiring within', async () => {
    await button(page, '30 days').click()
    await expect(list).toHaveCount(1)
    await expect(list).toContainText(['amber.example.test'])
    await expectScreen(page, 'domain-list-expiring.png')
    await field(page, 'Days').fill('4000')
    await button(page, 'Apply expiry filter').click()
    await expect(page.getByText('Enter a whole number of days, 0 to 3650.')).toBeVisible()
    await expectInvalid(page, 'Days')
    await expectScreen(page, 'domain-expiry-refused.png')
    await button(page, 'Any time').click()
    await expect(list).toHaveCount(3)
  })

  await test.step('export as CSV', async () => {
    const csv = await exportCsv(page, 'Export domains as CSV')
    expect(csv.name).toMatch(/^domains-\d{4}-\d{2}-\d{2}\.csv$/)
    expect(csv.text).toContain('"Name","Name (xn-- form)","Registrar","Client","Expires on","Price (EUR)"')
    expect(csv.text).toContain(
      '"amber.example.test","amber.example.test","Find Registrar","Find North Srl","2020-01-15","10.00","Annual","30","No",""'
    )
    expect(csv.text).toContain('"birch.example.test"')
    expect(csv.text).toContain('"zürich.example.test","xn--zrich-kva.example.test"')
    await expectToast(page, 'CSV file saved.')
  })

  for (const name of ['amber.example.test', 'birch.example.test', 'zürich.example.test']) await deleteDomain(page, name)
  await deleteRegistrar(page, registrar)
  await deleteClient(page, north)
  await deleteClient(page, south)
})

test('subdomains and services are managed, and counted in the client statistics', async ({ signedInPage: page }) => {
  const fqdn = 'www.tree.example.test'
  const subdomains = page.getByRole('list', { name: 'Domain subdomains' })
  const services = rows(page, `Services of ${fqdn}`)

  await createRegistrar(page, 'Tree Registrar')
  await createClient(page, { 'Legal name': 'Tree Holder Srl' })
  await field(page, 'New note').fill('Hosts the web site.')
  await button(page, 'Save new note').click()
  await expect(page.getByRole('list', { name: 'Client notes' })).toContainText('Hosts the web site.')
  await createDomain(page, {
    name: 'tree.example.test',
    registrar: 'Tree Registrar',
    client: 'Tree Holder Srl',
    expiresOn: '2099-01-15',
    price: '120'
  })

  await test.step('a subdomain with a service, saved at once', async () => {
    await button(page, 'Add subdomain').click()
    const form = page.getByRole('group', { name: 'New subdomain' })
    await form.getByRole('button', { name: 'Save new subdomain' }).click()
    await expect(form.getByText('Enter the label.')).toBeVisible()
    await expectInvalid(page, 'Label')
    await expectScreen(page, 'subdomain-form-refused.png')

    await field(page, 'Label').fill('www')
    await field(page, 'Environment').selectOption('PRODUCTION')
    await field(page, 'Notes').fill('The public site.')
    await form.getByRole('button', { name: 'Add a service' }).click()
    await form.getByLabel('Name', { exact: true }).fill('web')
    await form.getByRole('button', { name: 'Save this service' }).click()
    await expect(button(page, 'Remove service web from the new subdomain')).toBeVisible()
    await expectScreen(page, 'subdomain-form-with-service.png')
    await form.getByRole('button', { name: 'Save new subdomain' }).click()
    await expect(heading(page, fqdn)).toBeVisible()
    await expect(services).toHaveCount(1)
    await expectScreen(page, 'subdomain-added.png')
  })

  await test.step('a label that is taken', async () => {
    await button(page, 'Add subdomain').click()
    await field(page, 'Label').fill('www')
    await button(page, 'Save new subdomain').click()
    await expectToast(page, 'This domain already has a subdomain with that label. Choose another label.')
    await expectInvalid(page, 'Label')
    await expectScreen(page, 'subdomain-label-taken.png', [], { toasts: true })
    await closeToasts(page)
    await button(page, 'Cancel subdomain form').click()
  })

  await test.step('edit the subdomain', async () => {
    await button(page, `Edit subdomain ${fqdn}`).click()
    await expect(field(page, 'Label')).toHaveValue('www')
    await field(page, 'Environment').selectOption('STAGING')
    await button(page, 'Save subdomain').click()
    await expect(subdomains.getByText('Staging', { exact: true })).toBeVisible()
  })

  await test.step('a refused service', async () => {
    await button(page, `Add service to ${fqdn}`).click()
    await expect(page.getByText('No servers yet.')).toBeVisible()
    await field(page, 'Port').fill('70000')
    await field(page, 'URL').fill('ftp://example.com')
    await button(page, 'Save new service').click()
    await expect(page.getByText('Enter the service name.')).toBeVisible()
    await expect(page.getByText('Enter a port from 1 to 65535.')).toBeVisible()
    await expect(page.getByText('Enter an http or https address with no user name or password in it.')).toBeVisible()
    await expectInvalid(page, 'Name', 'Port', 'URL')
    await expectScreen(page, 'service-form-refused.png')
  })

  // A rule across two fields: it is checked once each field is right by itself.
  await test.step('an address with no server', async () => {
    await field(page, 'Name').fill('api')
    await field(page, 'Port').fill('8080')
    await field(page, 'URL').fill('https://api.tree.example.test')
    await field(page, 'IP or localhost').fill('192.0.2.10')
    await button(page, 'Save new service').click()
    await expect(page.getByText('Choose the server this address is on.')).toBeVisible()
    await expectScreen(page, 'service-form-no-server.png')
  })

  await test.step('a second service, billed on its own', async () => {
    await field(page, 'IP or localhost').fill('')
    await field(page, 'Version').fill('1.2.3')
    await field(page, 'Repository').fill('git@example.com:acme/api.git')
    await field(page, 'Billed on its own').check()
    await field(page, 'Price (EUR)').fill('5')
    await field(page, 'Invoiced').selectOption('MONTHLY')
    await field(page, 'Days to pay').fill('0')
    await button(page, 'Save new service').click()
    await expect(services).toHaveCount(2)
    await expect(services.filter({ hasText: 'api' })).toContainText('€5.00')
    await expect(services.filter({ hasText: 'api' })).toContainText('On receipt')
    await expectScreen(page, 'service-table.png')
  })

  await test.step('a service name that is taken', async () => {
    await button(page, `Add service to ${fqdn}`).click()
    await field(page, 'Name').fill('api')
    await button(page, 'Save new service').click()
    await expectToast(page, 'Already taken: this subdomain has a service with that name')
    await expectScreen(page, 'service-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await button(page, 'Cancel service form').click()
  })

  await test.step('sort and filter the services', async () => {
    const list = table(page, `Services of ${fqdn}`)
    const name = list.getByRole('button', { name: /^Name/ })
    await name.click()
    await expect(services).toContainText(['api', 'web'])
    await name.click()
    await expect(services).toContainText(['web', 'api'])
    await list.getByRole('textbox', { name: 'Filter Name' }).fill('api')
    await expect(services).toHaveCount(1)
    await list.getByRole('textbox', { name: 'Filter Name' }).fill('')
    await expect(services).toHaveCount(2)
  })

  await test.step('edit a service', async () => {
    await button(page, 'Edit service web').click()
    await expect(field(page, 'Name')).toHaveValue('web')
    await field(page, 'Version').fill('2.0')
    await button(page, 'Save service').click()
    await expect(services.filter({ hasText: 'web' })).toContainText('2.0')
  })

  await test.step('the client statistics', async () => {
    await page.getByRole('region', { name: 'Details' }).getByRole('link', { name: 'Tree Holder Srl' }).click()
    await page.getByRole('navigation', { name: 'Client pages' }).getByRole('link', { name: 'Statistics' }).click()

    const figure = (label: string) =>
      page
        .getByRole('main')
        .locator('dl > div')
        .filter({ has: page.getByText(label, { exact: true }) })
        .locator('dd')

    await expect(figure('Domains')).toHaveText('1')
    await expect(figure('Subdomains')).toHaveText('1')
    await expect(figure('Services')).toHaveText('2')
    await expect(figure('Notes')).toHaveText('1')
    // The domain's 120 a year and the service's 5 a month.
    await expect(figure('Yearly recurring revenue')).toHaveText('€180.00')
    await expect(figure('One-off revenue')).toHaveText('€0.00')
    await expect(page.getByRole('region', { name: 'Next expiry' })).toContainText('tree.example.test')
    await expect(table(page, 'Application databases by engine and environment')).toBeVisible()
    await expectScreen(page, 'client-statistics.png')
    await page.getByRole('navigation', { name: 'Client pages' }).getByRole('link', { name: 'Details' }).click()
    await expect(heading(page, 'Tree Holder Srl')).toBeVisible()
  })

  await test.step('delete a service and the subdomain', async () => {
    await openDomain(page, 'tree.example.test')
    await button(page, 'Delete service api').click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await confirmDialog(page, 'Delete service')
    await expect(services).toHaveCount(1)
    await button(page, `Delete subdomain ${fqdn}`).click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await expectScreen(page, 'subdomain-delete-confirm.png')
    await confirmDialog(page, 'Delete subdomain')
    await expect(page.getByText('No subdomains yet.')).toBeVisible()
  })

  await deleteDomain(page, 'tree.example.test')
  await deleteRegistrar(page, 'Tree Registrar')
  await deleteClient(page, 'Tree Holder Srl')
})

test('the credentials of a service are added, revealed, copied, edited and deleted', async ({ signedInPage: page }) => {
  const owner = 'panel of hosting'
  const credentials = page.getByRole('region', { name: 'Credentials of hosting', exact: true })
  const credential = page.getByRole('group', { name: 'Credential panel', exact: true })

  await createRegistrar(page, 'Vault Registrar')
  await createClient(page, { 'Legal name': 'Vault Holder Srl' })
  await createDomain(page, {
    name: 'vault.example.test',
    registrar: 'Vault Registrar',
    client: 'Vault Holder Srl',
    expiresOn: '2099-01-15',
    price: '20'
  })
  await addSubdomain(page, 'panel', 'hosting')

  await test.step('no credential yet, and a refused form', async () => {
    await button(page, 'Show credentials of hosting').click()
    await expect(credentials.getByText('No credentials.')).toBeVisible()
    await button(page, 'Add credential to hosting').click()
    await field(page, 'Address').fill('panel.example.com')
    await button(page, 'Save new credential').click()
    await expect(page.getByText('Enter a label.')).toBeVisible()
    await expect(page.getByText('Enter the secret.')).toBeVisible()
    await expect(
      page.getByText('Enter an http, https, ftp, ftps or sftp address with no user name or password in it.')
    ).toBeVisible()
    await expectInvalid(page, 'Label', 'Address', 'Secret')
    await expectScreen(page, 'credential-form-refused.png')
  })

  await test.step('add', async () => {
    await field(page, 'Label').fill('panel')
    await field(page, 'Address').fill('https://panel.example.com')
    await field(page, 'Username').fill('panel-user')
    await field(page, 'Secret').fill('fake-pw-1')
    await button(page, 'Save new credential').click()
    await expect(credential).toContainText('Control panel')
    await expect(credential).toContainText('https://panel.example.com')
    await expect(credential).toContainText('********')
    await expectScreen(page, 'credential-added.png')
  })

  await test.step('a label that is taken', async () => {
    await button(page, 'Add credential to hosting').click()
    await field(page, 'Label').fill('panel')
    await field(page, 'Secret').fill('fake-pw-2')
    await button(page, 'Save new credential').click()
    await expectToast(page, 'This service already has a credential with that label. Choose another label.')
    await expectInvalid(page, 'Label')
    await expectScreen(page, 'credential-label-taken.png', [], { toasts: true })
    await closeToasts(page)
    await button(page, 'Cancel credential form').click()
  })

  await test.step('reveal and hide', async () => {
    await reveal(page, owner, 'fake-pw-1')
    await expectScreen(page, 'credential-revealed.png')
    await button(page, `Hide secret of ${owner}`).click()
    await expect(credential).toContainText('********')
  })

  await test.step('copy', async () => {
    await button(page, `Copy username of ${owner}`).click()
    await expectClipboard(page, 'panel-user')
    await expectToast(page, 'Copied.')
    await button(page, `Copy address of ${owner}`).click()
    await expectClipboard(page, 'https://panel.example.com')
    // Masked: copied without being shown.
    await button(page, `Copy secret of ${owner}`).click()
    await expectToast(page, 'Secret copied.')
    await expectClipboard(page, 'fake-pw-1')
    await expect(credential).toContainText('********')
  })

  await test.step('edit', async () => {
    await button(page, `Edit credential ${owner}`).click()
    await expect(field(page, 'Label')).toHaveValue('panel')
    await expect(field(page, 'Secret')).toHaveValue('')
    await expectScreen(page, 'credential-edit-form.png')
    await field(page, 'Kind').selectOption('API_KEY')
    await field(page, 'Label').fill('token')
    await field(page, 'Secret').fill('fake-pw-3')
    await button(page, 'Save credential').click()
    await expect(page.getByRole('group', { name: 'Credential token', exact: true })).toContainText('API key')
    await reveal(page, 'token of hosting', 'fake-pw-3')
    await button(page, 'Hide secret of token of hosting').click()
  })

  await test.step('delete', async () => {
    await button(page, 'Delete credential token of hosting').click()
    await expect(page.getByRole('alertdialog')).toBeVisible()
    await confirmDialog(page, 'Delete credential')
    await expectToast(page, 'Deleted the credential token.')
    await expect(credentials.getByText('No credentials.')).toBeVisible()
    await button(page, 'Hide credentials of hosting').click()
    await expect(credentials).toBeHidden()
  })

  await deleteDomain(page, 'vault.example.test')
  await deleteRegistrar(page, 'Vault Registrar')
  await deleteClient(page, 'Vault Holder Srl')
})

test('the daily reminder mails the admin the domains close to their date, once each', async ({ signedInPage: page }) => {
  const registrar = 'Remind Registrar'
  const client = 'Remind Holder Srl'
  /** The date `days` from today, UTC, as the service counts it. */
  const inDays = (days: number): string => new Date(Date.now() + days * 86_400_000).toISOString().slice(0, 10)
  const soon = inDays(5)
  const addDomain = (name: string, expiresOn: string) => createDomain(page, { name, registrar, client, expiresOn, price: '10' })

  await createRegistrar(page, registrar)
  await createClient(page, { 'Legal name': client })
  await addDomain('far.example.test', inDays(60))

  await test.step('nothing close to its date: no mail', async () => {
    const run = await runDomainReminders()
    expect(run.output).toContain('Domain reminders: nothing to send.')
    expect(run.code).toBe(0)
    expect(await sentMails()).toEqual([])
  })

  await test.step('a domain five days from its date is mailed to the admin', async () => {
    await addDomain('soon.example.test', soon)
    const run = await runDomainReminders()
    expect(run.output).toContain('Domain reminders: sent, 1 domain(s).')
    expect(run.code).toBe(0)

    const mails = await sentMails()
    expect(mails).toHaveLength(1)
    expect(mails[0]).toMatchObject({ to: admin.email, from: 'qpanel@example.com', subject: 'qPanel: 1 domain expires soon' })
    // "in 4 days" if midnight UTC passed between the two.
    expect(mails[0]?.text).toMatch(new RegExp(`- soon\\.example\\.test: ${soon}, in [45] days\\. Registrar: ${registrar}\\.`))
    expect(mails[0]?.text).not.toContain('far.example.test')
  })

  await test.step('the next run does not send it again', async () => {
    const run = await runDomainReminders()
    expect(run.output).toContain('Domain reminders: nothing to send.')
    expect(run.code).toBe(0)
    expect(await sentMails()).toHaveLength(1)
  })
})
