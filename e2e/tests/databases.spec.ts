import type { Locator, Page } from '@playwright/test'

import { admin } from '../support/stack.ts'
import { closeToasts, confirmDialog, expect, expectScreen, expectToast, openSection, test, toast } from '../support/test.ts'

/*
 * Database instances, their management accounts and application databases, the connection panels, the link between a subdomain
 * and a database user, and the page note. Every test makes what it needs, datacenter and servers included, and deletes it.
 */

type Scope = Page | Locator

const field = (scope: Scope, name: string): Locator => scope.getByLabel(name, { exact: true })

const button = (scope: Scope, name: string): Locator => scope.getByRole('button', { name, exact: true })

const link = (scope: Scope, name: string): Locator => scope.getByRole('link', { name, exact: true })

const heading = (scope: Scope, name: string, level = 1): Locator => scope.getByRole('heading', { name, level, exact: true })

/** The card of a node in the instance form: its fields and its "Add IP" say which node by it. */
const card = (page: Page, number: number): Locator => page.getByRole('group', { name: `Node ${number}`, exact: true })

const region = (scope: Scope, name: string): Locator => scope.getByRole('region', { name, exact: true })

const table = (scope: Scope, name: string): Locator => scope.getByRole('table', { name, exact: true })

/** The names in the instance list: its datacenters are links too. */
const instanceNames = (page: Page): Locator => table(page, 'Instances').locator('a[href^="/instances/"]')

const expectRefused = async (control: Locator, message: string): Promise<void> => {
  await expect(control).toHaveAttribute('aria-invalid', 'true')
  await expect(control).toHaveAccessibleDescription(message)
}

const expectClipboard = async (page: Page, text: string): Promise<void> => {
  await expect.poll(() => page.evaluate(() => navigator.clipboard.readText())).toContain(text)
}

/**
 * A stored password is asked for again when the login is more than ten minutes old, which depends on how slow the host
 * is: the dialog is answered if it opens, and is in no picture.
 */
const answerIfAsked = async (page: Page, done: Locator): Promise<void> => {
  const dialog = page.getByRole('alertdialog', { name: 'Type your password' })

  await expect(done.or(dialog).first()).toBeVisible()
  if (await dialog.isVisible()) {
    await field(dialog, 'Password').fill(admin.password)
    await button(dialog, 'Confirm password').click()
  }
  await expect(done).toBeVisible()
}

interface ServerSeed {
  name: string
  ip?: string
}

const addDatacenter = async (page: Page, name: string, place: string, servers: ServerSeed[]): Promise<void> => {
  await openSection(page, 'Datacenters')
  await link(page, 'New datacenter').click()
  await field(page, 'Name').fill(name)
  await field(page, 'Region').fill(place)
  await button(page, 'Save new datacenter').click()
  await expect(heading(page, name)).toBeVisible()

  for (const server of servers) {
    await button(page, 'Add server').click()
    const form = page.getByRole('group', { name: 'New server', exact: true })
    await field(form, 'Server name').fill(server.name)
    await field(form, 'CPU type').selectOption('VIRTUAL')
    if (server.ip !== undefined) await field(form, 'Private IPv4').fill(server.ip)
    await button(form, 'Save new server').click()
    await expect(link(table(page, 'Servers'), server.name)).toBeVisible()
  }
}

const removeDatacenter = async (page: Page, name: string, servers: string[]): Promise<void> => {
  await openSection(page, 'Datacenters')
  await link(page, `Servers of datacenter ${name}`).click()
  await expect(heading(page, name)).toBeVisible()

  for (const server of servers) {
    await button(page, `Delete server ${server}`).click()
    await confirmDialog(page, 'Delete server')
    await expectToast(page, `Deleted ${server}.`)
  }

  await openSection(page, 'Datacenters')
  await button(page, `Delete datacenter ${name}`).click()
  await confirmDialog(page, 'Delete datacenter')
  await expectToast(page, `Deleted ${name}.`)
}

const newInstance = async (page: Page): Promise<void> => {
  await openSection(page, 'Instances')
  await link(page, 'New instance').click()
  await expect(heading(page, 'New instance')).toBeVisible()
  // The form is drawn once the datacenters are there.
  await expect(field(page, 'Name')).toBeVisible()
}

interface NodeSeed {
  datacenter: string
  server: string
  role?: string
}

const fillNode = async (page: Page, number: number, node: NodeSeed): Promise<void> => {
  await field(card(page, number), 'Datacenter').selectOption({ label: node.datacenter })
  await field(card(page, number), 'Host').selectOption({ label: node.server })
  if (node.role !== undefined) await field(card(page, number), 'Role').selectOption({ label: node.role })
}

interface InstanceSeed {
  name: string
  engine: 'MongoDB' | 'Redis' | 'PostgreSQL' | 'MySQL'
  topology?: string
  version?: string
  environments: string[]
  nodes: NodeSeed[]
}

const fillInstance = async (page: Page, seed: InstanceSeed): Promise<void> => {
  await field(page, 'Name').fill(seed.name)
  await field(page, 'Engine').selectOption({ label: seed.engine })
  if (seed.topology !== undefined) await field(page, 'Topology').selectOption({ label: seed.topology })
  if (seed.version !== undefined) await field(page, 'Version').fill(seed.version)
  for (const environment of seed.environments) await page.getByRole('switch', { name: environment, exact: true }).check()

  for (const [index, node] of seed.nodes.entries()) {
    if (index > 0) await button(page, 'Add node').click()
    await fillNode(page, index + 1, node)
  }
}

const saveNewInstance = async (page: Page, name: string): Promise<void> => {
  await button(page, 'Save new instance').click()
  await expect(heading(page, name)).toBeVisible()
}

const createInstance = async (page: Page, seed: InstanceSeed): Promise<void> => {
  await newInstance(page)
  await fillInstance(page, seed)
  await saveNewInstance(page, seed.name)
}

const openInstance = async (page: Page, name: string): Promise<void> => {
  await openSection(page, 'Instances')
  await link(table(page, 'Instances'), name).click()
  await expect(heading(page, name)).toBeVisible()
}

const deleteDatabase = async (page: Page, name: string): Promise<void> => {
  await button(page, `Delete database ${name}`).click()
  await confirmDialog(page, 'Delete database')
  await expect(heading(page, name, 3)).toHaveCount(0)
}

/** An application database still on the instance refuses the delete, so those are named. */
const removeInstance = async (page: Page, name: string, databases: string[] = []): Promise<void> => {
  await openInstance(page, name)
  for (const database of databases) await deleteDatabase(page, database)
  await button(page, 'Delete instance').click()
  await confirmDialog(page, 'Delete instance')
  await expect(page).toHaveURL(/\/instances$/)
}

test('an instance is refused, made, edited and deleted', async ({ signedInPage: page }) => {
  await test.step('servers to run it on, one of them with no address', async () => {
    await addDatacenter(page, 'Solo Falkenstein', 'fsn1', [{ name: 'solo-a', ip: '192.0.2.10' }, { name: 'solo-bare' }])
  })

  await test.step('the empty list and the empty form', async () => {
    await openSection(page, 'Instances')
    await expect(page.getByText('No instances found.')).toBeVisible()
    await expectScreen(page, 'instance-list-empty.png')

    await newInstance(page)
    await expectScreen(page, 'instance-create-form.png')
  })

  await test.step('an empty form is refused', async () => {
    await button(page, 'Save new instance').click()
    await expectRefused(field(page, 'Name'), 'Enter the instance name.')
    await expect(page.getByRole('switch', { name: 'Production', exact: true })).toHaveAttribute('aria-invalid', 'true')
    await expect(page.getByText('Choose at least one environment.')).toBeVisible()
    await expectRefused(field(card(page, 1), 'Datacenter'), 'Choose the datacenter.')
    await expectRefused(field(card(page, 1), 'Host'), 'Choose the server.')
    await expectScreen(page, 'instance-create-empty-refused.png')
  })

  await test.step('a server with no address needs one written', async () => {
    await fillInstance(page, {
      name: 'Ledger db',
      engine: 'PostgreSQL',
      environments: ['Production'],
      nodes: [{ datacenter: 'Solo Falkenstein', server: 'solo-bare' }]
    })
    await button(page, 'Save new instance').click()
    await expectRefused(field(card(page, 1), 'IP'), 'This server has no IP address: write one.')
    await expect(page).toHaveURL(/\/instances\/new$/)
    await expectScreen(page, 'instance-create-no-address.png')
  })

  await test.step('a bad address and a bad parameter are refused', async () => {
    await field(card(page, 1), 'Host').selectOption({ label: 'solo-a' })
    await expect(field(card(page, 1), 'IP')).toHaveAttribute('placeholder', '192.0.2.10')
    await expect(field(card(page, 1), 'Port')).toHaveAttribute('placeholder', '5432')
    await field(card(page, 1), 'IP').fill('http://solo')
    await field(card(page, 1), 'Port').fill('99999')
    await button(page, 'Add parameter').click()
    await field(page, 'Parameter 1 key').fill('connect_timeout')
    await field(page, 'Parameter 1 type').selectOption({ label: 'Number' })
    await field(page, 'Parameter 1 value').fill('soon')
    await button(page, 'Save new instance').click()

    await expectRefused(field(card(page, 1), 'IP'), 'Enter a host name or an IP address, with no port or scheme.')
    await expectRefused(field(card(page, 1), 'Port'), 'Enter a port from 1 to 65535.')
    await expectRefused(field(page, 'Parameter 1 value'), 'Enter a number.')
    await expectScreen(page, 'instance-create-address-refused.png')
  })

  await test.step('it is saved and shown', async () => {
    await field(card(page, 1), 'IP').fill('')
    await field(card(page, 1), 'Port').fill('')
    await field(page, 'Parameter 1 value').fill('10')
    await field(page, 'Version').fill('16.4')
    await field(page, 'Notes').fill('Main ledger database.')
    await saveNewInstance(page, 'Ledger db')

    await expect(table(page, 'Instance nodes')).toContainText('192.0.2.10:5432')
    await expect(region(page, 'Parameters')).toContainText('connect_timeout')
    await expect(page.getByText('No management accounts yet.')).toBeVisible()
    await expect(page.getByText('No application databases yet.')).toBeVisible()
    await expectScreen(page, 'instance-detail.png')
  })

  await test.step('a second one with the same name is refused', async () => {
    await newInstance(page)
    await fillInstance(page, {
      name: 'Ledger db',
      engine: 'PostgreSQL',
      environments: ['Testing'],
      nodes: [{ datacenter: 'Solo Falkenstein', server: 'solo-a' }]
    })
    await button(page, 'Save new instance').click()
    await expectToast(page, 'An instance with this name already exists. Choose another name.')
    await expectRefused(field(page, 'Name'), 'An instance with this name already exists. Choose another name.')
    await expectScreen(page, 'instance-create-name-taken.png', [], { toasts: true })
    await closeToasts(page)

    await link(page, 'Cancel instance form').click()
    await expect(instanceNames(page)).toHaveText(['Ledger db'])
  })

  await test.step('it is edited', async () => {
    await openInstance(page, 'Ledger db')
    await link(page, 'Edit instance').click()
    await expect(heading(page, 'Edit instance')).toBeVisible()
    await expect(field(page, 'Name')).toHaveValue('Ledger db')
    await expect(page.getByText('An instance keeps its engine.')).toBeVisible()
    await expect(field(card(page, 1), 'IP')).toHaveAttribute('placeholder', '192.0.2.10')
    await expectScreen(page, 'instance-edit-form.png')

    await field(page, 'Version').fill('17.2')
    await page.getByRole('switch', { name: 'Uses TLS', exact: true }).check()
    await page.getByRole('switch', { name: 'Staging', exact: true }).check()
    await button(page, 'Save instance').click()

    await expect(heading(page, 'Ledger db')).toBeVisible()
    await expect(region(page, 'Details').getByText('17.2', { exact: true })).toBeVisible()
    await expect(region(page, 'Details').getByText('Staging, Production', { exact: true })).toBeVisible()
    await expect(region(page, 'Details').getByText('Yes', { exact: true })).toBeVisible()
  })

  await test.step('it is deleted, and so are its servers', async () => {
    await button(page, 'Delete instance').click()
    await expect(page.getByRole('alertdialog', { name: 'Delete this instance?' })).toBeVisible()
    await expectScreen(page, 'instance-delete-dialog.png')
    await confirmDialog(page, 'Delete instance')
    await expect(page.getByText('No instances found.')).toBeVisible()

    await removeDatacenter(page, 'Solo Falkenstein', ['solo-a', 'solo-bare'])
  })
})

test('a replica set and a Sentinel deployment take several nodes with roles', async ({ signedInPage: page }) => {
  await test.step('servers in two datacenters', async () => {
    await addDatacenter(page, 'Fleet Falkenstein', 'fsn1', [
      { name: 'fleet-a', ip: '192.0.2.21' },
      { name: 'fleet-b', ip: '192.0.2.22' }
    ])
    await addDatacenter(page, 'Fleet Helsinki', 'hel1', [{ name: 'fleet-c', ip: '192.0.2.23' }])
  })

  await test.step('a standalone instance takes one node only', async () => {
    await newInstance(page)
    await expect(button(page, 'Add node')).toHaveCount(0)

    await fillInstance(page, {
      name: 'Events mongo',
      engine: 'MongoDB',
      topology: 'Replica set',
      environments: ['Staging', 'Production'],
      nodes: [
        { datacenter: 'Fleet Falkenstein', server: 'fleet-a' },
        { datacenter: 'Fleet Falkenstein', server: 'fleet-b' },
        { datacenter: 'Fleet Helsinki', server: 'fleet-c' }
      ]
    })
    await button(page, 'Add node').click()
    await expect(page.getByRole('group', { name: 'Node 4', exact: true })).toBeVisible()
    await button(page, 'Remove node 4').click()
    await expect(page.getByRole('group', { name: 'Node 4', exact: true })).toHaveCount(0)

    await field(page, 'Topology').selectOption({ label: 'Standalone' })
    const crowded = 'A standalone instance has one node: remove the extra ones, or choose another topology.'
    await expect(page.getByRole('alert').filter({ hasText: crowded })).toBeVisible()
    await expect(button(page, 'Add node')).toHaveCount(0)
    await button(page, 'Save new instance').click()
    await expect(page).toHaveURL(/\/instances\/new$/)
    await expectScreen(page, 'instance-standalone-several-nodes.png')
  })

  await test.step('a MongoDB replica set with roles, order and parameters', async () => {
    await field(page, 'Topology').selectOption({ label: 'Replica set' })
    await field(page, 'Replica set name').fill('rs0')
    await field(card(page, 1), 'Role').selectOption({ label: 'Data node' })
    await field(card(page, 2), 'Role').selectOption({ label: 'Data node' })
    await field(card(page, 3), 'Role').selectOption({ label: 'Arbiter' })

    await button(page, 'Move node 3 up').click()
    await expect(field(card(page, 2), 'Role')).toHaveValue('arbiter')
    await button(page, 'Move node 2 down').click()
    await expect(field(card(page, 3), 'Role')).toHaveValue('arbiter')

    await button(page, 'Add parameter').click()
    await field(page, 'Parameter 1 key').fill('authSource')
    await field(page, 'Parameter 1 value').fill('admin')
    await button(page, 'Add parameter').click()
    await field(page, 'Parameter 2 key').fill('maxPoolSize')
    await field(page, 'Parameter 2 type').selectOption({ label: 'Number' })
    await field(page, 'Parameter 2 value').fill('20')
    await button(page, 'Add parameter').click()
    await field(page, 'Parameter 3 key').fill('retryWrites')
    await field(page, 'Parameter 3 type').selectOption({ label: 'Yes or no' })
    await field(page, 'Parameter 3 value').selectOption({ label: 'Yes' })
    await button(card(page, 1), 'Add IP').click()
    await field(card(page, 1), 'IP 2').fill('198.51.100.21')
    await button(card(page, 2), 'Add IP').click()
    await button(page, 'Remove address 2 of node 2').click()
    await expect(field(card(page, 2), 'IP 2')).toHaveCount(0)
    for (const [index, address] of ['192.0.2.21', '192.0.2.22', '192.0.2.23'].entries()) {
      await expect(field(card(page, index + 1), 'IP')).toHaveAttribute('placeholder', address)
    }
    await expectScreen(page, 'instance-mongo-form.png')

    await saveNewInstance(page, 'Events mongo')
    await expect(region(page, 'Details').getByText('rs0', { exact: true })).toBeVisible()
    await expect(table(page, 'Instance nodes')).toContainText('Arbiter')
    await expect(table(page, 'Instance nodes')).toContainText('192.0.2.21:27017, 198.51.100.21:27017')
    await expect(table(page, 'Instance nodes')).toContainText('192.0.2.23:27017')
    await expect(region(page, 'Parameters')).toContainText('maxPoolSize')
    await expectScreen(page, 'instance-mongo-detail.png')
  })

  await test.step('a Sentinel deployment with its master name', async () => {
    await newInstance(page)
    await fillInstance(page, {
      name: 'Session sentinel',
      engine: 'Redis',
      topology: 'Sentinel',
      environments: ['Production'],
      nodes: [
        { datacenter: 'Fleet Falkenstein', server: 'fleet-a', role: 'Data node' },
        { datacenter: 'Fleet Falkenstein', server: 'fleet-b', role: 'Sentinel' }
      ]
    })
    await field(page, 'Master name').fill('sessions')
    await expect(field(card(page, 2), 'Port')).toHaveAttribute('placeholder', '26379')
    await expectScreen(page, 'instance-sentinel-form.png')

    await saveNewInstance(page, 'Session sentinel')
    await expect(table(page, 'Instance nodes')).toContainText('192.0.2.22:26379')
  })

  await test.step('its connection goes through the Sentinel only', async () => {
    const accounts = region(page, 'Management accounts')
    await button(accounts, 'Add account').click()
    await field(accounts, 'Username').fill('sentinel_admin')
    await field(accounts, 'Password').fill('fake-pw-1')
    await button(accounts, 'Save new account').click()
    await button(accounts, 'Show connection of sentinel_admin').click()

    const connection = region(page, 'Connection of sentinel_admin')
    await expect(connection.getByText('Sentinel (ioredis)', { exact: true })).toBeVisible()
    await expect(button(connection, 'Copy Sentinel (ioredis)')).toBeVisible()
    await expect(button(connection, 'Copy Connection string')).toHaveCount(0)
    await expectScreen(page, 'connection-redis-sentinel.png')
  })

  await test.step('clean up', async () => {
    await removeInstance(page, 'Events mongo')
    await removeInstance(page, 'Session sentinel')
    await removeDatacenter(page, 'Fleet Falkenstein', ['fleet-a', 'fleet-b'])
    await removeDatacenter(page, 'Fleet Helsinki', ['fleet-c'])
  })
})

test('the instance list is searched, filtered and sorted, and an engine has its figures', async ({ signedInPage: page }) => {
  const names = instanceNames(page)
  const all = ['Alpha postgres', 'Bravo mysql', 'Charlie redis']

  await test.step('three instances of three engines', async () => {
    await addDatacenter(page, 'Index Falkenstein', 'fsn1', [
      { name: 'index-a', ip: '192.0.2.31' },
      { name: 'index-b', ip: '192.0.2.32' }
    ])
    await addDatacenter(page, 'Index Helsinki', 'hel1', [{ name: 'index-c', ip: '192.0.2.33' }])

    await createInstance(page, {
      name: 'Alpha postgres',
      engine: 'PostgreSQL',
      topology: 'High-availability cluster',
      version: '16.4',
      environments: ['Development'],
      nodes: [
        { datacenter: 'Index Falkenstein', server: 'index-a', role: 'Data node' },
        { datacenter: 'Index Falkenstein', server: 'index-b', role: 'Witness' }
      ]
    })

    await newInstance(page)
    await fillInstance(page, {
      name: 'Bravo mysql',
      engine: 'MySQL',
      topology: 'Source with replicas',
      version: '8.4',
      environments: ['Production'],
      nodes: [
        { datacenter: 'Index Helsinki', server: 'index-c', role: 'Source' },
        { datacenter: 'Index Falkenstein', server: 'index-b', role: 'Replica' }
      ]
    })
    // Not check(): the box is drawn from the parameter rows, so it is ticked one render after the click.
    const revokes = page.getByRole('switch', { name: 'MySQL partial revokes', exact: true })
    await revokes.click()
    await expect(revokes).toBeChecked()
    await expect(field(page, 'Parameter 1 key')).toHaveValue('partialRevokes')
    await expectScreen(page, 'instance-mysql-form.png')
    await saveNewInstance(page, 'Bravo mysql')

    await createInstance(page, {
      name: 'Charlie redis',
      engine: 'Redis',
      environments: ['Testing', 'Production'],
      nodes: [{ datacenter: 'Index Falkenstein', server: 'index-b' }]
    })
  })

  await test.step('the list and its search', async () => {
    await openSection(page, 'Instances')
    await expect(names).toHaveText(all)
    await expectScreen(page, 'instance-list.png')

    const search = page.getByRole('searchbox', { name: 'Search instances', exact: true })
    await search.fill('mysql')
    await button(page, 'Search instances now').click()
    await expect(names).toHaveText(['Bravo mysql'])
    await expectScreen(page, 'instance-list-search.png')
    await search.fill('')
    await button(page, 'Search instances now').click()
    await expect(names).toHaveText(all)
  })

  await test.step('the filters above the table', async () => {
    await field(page, 'Engine').selectOption({ label: 'Redis' })
    await expect(names).toHaveText(['Charlie redis'])
    await field(page, 'Engine').selectOption({ label: 'All engines' })
    await field(page, 'Environment').selectOption({ label: 'Production' })
    await expect(names).toHaveText(['Bravo mysql', 'Charlie redis'])
    await field(page, 'Environment').selectOption({ label: 'All environments' })
    await field(page, 'Datacenter').selectOption({ label: 'Index Helsinki' })
    await expect(names).toHaveText(['Bravo mysql'])
    await field(page, 'Datacenter').selectOption({ label: 'All datacenters' })
    await expect(names).toHaveText(all)
  })

  await test.step('the column filters', async () => {
    await field(page, 'Filter Nodes min').fill('2')
    await expect(names).toHaveText(['Alpha postgres', 'Bravo mysql'])
    await field(page, 'Filter Engine').selectOption({ label: 'MySQL' })
    await expect(names).toHaveText(['Bravo mysql'])
    await expectScreen(page, 'instance-list-column-filters.png')
    await field(page, 'Filter Engine').selectOption('')
    await field(page, 'Filter Nodes min').fill('')
    await expect(names).toHaveText(all)
  })

  await test.step('the sort', async () => {
    const list = table(page, 'Instances')
    const byName = list.getByRole('button', { name: /^Name/ })
    await byName.click()
    await byName.click()
    await expect(names).toHaveText(['Charlie redis', 'Bravo mysql', 'Alpha postgres'])
    await list.getByRole('button', { name: /^Engine/ }).click({ modifiers: ['Shift'] })
    await expect(list.getByRole('columnheader', { name: /^Name/ })).toHaveAttribute('aria-sort', 'descending')
    await expect(list.getByRole('button', { name: /^Engine/ })).toHaveAccessibleName(/priority 2 of 2/)
    await expectScreen(page, 'instance-list-sorted.png')
  })

  await test.step('the figures of one engine, from the dashboard', async () => {
    await openSection(page, 'Dashboard')
    await link(table(page, 'Database instances by engine'), 'PostgreSQL').click()
    await expect(heading(page, 'PostgreSQL')).toBeVisible()
    await expect(table(page, 'Instances by version')).toContainText('16.4')
    await expectScreen(page, 'engine-postgres.png')
  })

  await test.step('clean up', async () => {
    for (const name of all) await removeInstance(page, name)
    await removeDatacenter(page, 'Index Falkenstein', ['index-a', 'index-b'])
    await removeDatacenter(page, 'Index Helsinki', ['index-c'])
  })
})

test('a management account has roles, a stored password and its connection strings', async ({ signedInPage: page }) => {
  const accounts = region(page, 'Management accounts')
  const password = page.getByRole('group', { name: 'Password of dba', exact: true })
  const connection = region(page, 'Connection of dba')
  const uri = (secret: string, host: string): string => `postgresql://dba:${secret}@${host}:5432/postgres?sslmode=disable`

  await test.step('a primary with a standby', async () => {
    await addDatacenter(page, 'Access Falkenstein', 'fsn1', [
      { name: 'acc-a', ip: '192.0.2.41' },
      { name: 'acc-b', ip: '192.0.2.42' }
    ])
    await createInstance(page, {
      name: 'Access postgres',
      engine: 'PostgreSQL',
      topology: 'Primary with standbys',
      environments: ['Production'],
      nodes: [
        { datacenter: 'Access Falkenstein', server: 'acc-a', role: 'Standby' },
        { datacenter: 'Access Falkenstein', server: 'acc-b', role: 'Primary' }
      ]
    })
  })

  await test.step('the account form refuses a blank username and a role twice', async () => {
    await button(accounts, 'Add account').click()
    await button(accounts, 'Save new account').click()
    await expectRefused(field(accounts, 'Username'), 'Enter the username.')

    await field(accounts, 'Add a role from the catalogue').selectOption('CREATEDB')
    await field(accounts, 'Add another role').fill('reporting_ro')
    await field(accounts, 'Add another role').press('Enter')
    await expect(accounts.getByText('Not in the catalogue')).toBeVisible()
    await field(accounts, 'Add another role').fill('reporting_ro')
    await button(accounts, 'Add role').click()
    await expectRefused(field(accounts, 'Add another role'), 'This role is already listed.')
    await expectScreen(page, 'account-form-refused.png')
  })

  await test.step('it is added', async () => {
    await field(accounts, 'Add another role').fill('')
    await field(accounts, 'Username').fill('dba')
    await field(accounts, 'Password').fill('fake-pw-1')
    await field(accounts, 'Notes').fill('Agency admin account.')
    await button(accounts, 'Save new account').click()
    await expect(table(page, 'Instance accounts').getByRole('rowheader')).toHaveText(['dba'])
    await expectScreen(page, 'account-list.png')
  })

  await test.step('the password is shown, hidden and copied', async () => {
    await button(page, 'Show password of dba').click()
    await answerIfAsked(page, password.getByText('fake-pw-1', { exact: true }))
    await expectScreen(page, 'account-password-revealed.png')
    await button(page, 'Hide password of dba').click()
    await expect(password.getByText('fake-pw-1', { exact: true })).toHaveCount(0)

    await button(page, 'Copy password of dba').click()
    await answerIfAsked(page, toast(page, 'Password copied.'))
    await expectClipboard(page, 'fake-pw-1')
  })

  await test.step('the connection, masked, by role, copied and revealed', async () => {
    await button(accounts, 'Show connection of dba').click()
    await expect(connection.getByText(uri('********', '192.0.2.41'), { exact: true })).toBeVisible()
    for (const output of [
      'Connection string',
      'Keyword/value connection string',
      'psql',
      'Environment variables (libpq)',
      'Environment variable',
      'JDBC URL',
      'node-postgres Pool',
      'Create script'
    ]) {
      await expect(button(connection, `Copy ${output}`)).toBeVisible()
    }
    await expectScreen(page, 'connection-postgres.png')

    await field(connection, 'Nodes named for dba').selectOption({ label: 'By role' })
    await expect(connection.getByText(uri('********', '192.0.2.42'), { exact: true })).toBeVisible()

    await closeToasts(page)
    await button(connection, 'Copy Connection string').click()
    await answerIfAsked(page, toast(page, /^Copied\./))
    await expectClipboard(page, uri('fake-pw-1', '192.0.2.42'))
    // Copying asks for the password for the clipboard alone: the screen stays masked.
    await expect(connection.getByText(uri('********', '192.0.2.42'), { exact: true })).toBeVisible()

    await button(connection, 'Reveal password in the connection of dba').click()
    await answerIfAsked(page, button(connection, 'Hide password from the connection of dba'))
    await expect(connection.getByText(uri('fake-pw-1', '192.0.2.42'), { exact: true })).toBeVisible()
    await expectScreen(page, 'connection-postgres-revealed-by-role.png')
    await button(connection, 'Hide password from the connection of dba').click()
    await button(accounts, 'Hide connection of dba').click()
    await expect(connection).toHaveCount(0)
  })

  await test.step('it is edited and its password removed', async () => {
    await button(accounts, 'Edit account dba').click()
    await expect(field(accounts, 'Username')).toHaveValue('dba')
    await expect(accounts.getByText('A password is stored. Leave this empty to keep it, or type a new one.')).toBeVisible()
    await expectScreen(page, 'account-edit-form.png')

    await button(accounts, 'Remove password').click()
    await expect(accounts.getByText('The password will be removed when you save.')).toBeVisible()
    await button(accounts, 'Save account').click()
    await expect(password).toContainText('No password stored')

    await button(accounts, 'Show connection of dba').click()
    await expect(connection.getByText('No password is stored: the outputs carry a placeholder where it goes.')).toBeVisible()
    await closeToasts(page)
    await button(connection, 'Copy Connection string').click()
    await expectToast(page, 'Copied. No password is saved: replace ******** with it.')
    await expectScreen(page, 'connection-no-password.png', [], { toasts: true })
  })

  await test.step('it is deleted, with the instance', async () => {
    await closeToasts(page)
    await button(accounts, 'Delete account dba').click()
    await expect(page.getByRole('alertdialog', { name: 'Delete this account?' })).toBeVisible()
    await expectScreen(page, 'account-delete-dialog.png')
    await confirmDialog(page, 'Delete account')
    await expect(accounts.getByText('No management accounts yet.')).toBeVisible()

    await removeInstance(page, 'Access postgres')
    await removeDatacenter(page, 'Access Falkenstein', ['acc-a', 'acc-b'])
  })
})

test('application databases and their users are managed on an instance', async ({ signedInPage: page }) => {
  const databases = region(page, 'Application databases')

  await test.step('a MySQL instance', async () => {
    await addDatacenter(page, 'Store Falkenstein', 'fsn1', [{ name: 'store-a', ip: '192.0.2.51' }])
    await createInstance(page, {
      name: 'Store mysql',
      engine: 'MySQL',
      environments: ['Production'],
      nodes: [{ datacenter: 'Store Falkenstein', server: 'store-a' }]
    })
  })

  await test.step('a database is refused without a name, added, refused twice and renamed', async () => {
    await button(databases, 'Add database').click()
    await button(databases, 'Save new database').click()
    await expectRefused(field(databases, 'Database name'), 'Enter the database name.')
    await expectScreen(page, 'database-name-refused.png')
    await field(databases, 'Database name').fill('shop')
    await button(databases, 'Save new database').click()
    await expect(heading(databases, 'shop', 3)).toBeVisible()
    await expect(databases.getByText('No users.')).toBeVisible()

    const taken = 'A database with this name already exists on the instance. Choose another name.'
    await button(databases, 'Add database').click()
    await field(databases, 'Database name').fill('shop')
    await button(databases, 'Save new database').click()
    await expectToast(page, taken)
    await expectRefused(field(databases, 'Database name'), taken)
    await expectScreen(page, 'database-name-taken.png', [], { toasts: true })
    await closeToasts(page)
    await button(databases, 'Cancel database form').click()

    await button(databases, 'Rename database shop').click()
    await expect(field(databases, 'Database name')).toHaveValue('shop')
    await field(databases, 'Database name').fill('storefront')
    await button(databases, 'Save database').click()
    await expect(heading(databases, 'storefront', 3)).toBeVisible()
  })

  await test.step('a user is added', async () => {
    await button(databases, 'Add user to storefront').click()
    await field(databases, 'Username').fill('app_user')
    await field(databases, 'Host part').fill('shop host')
    await button(databases, 'Save new user').click()
    await expectRefused(field(databases, 'Host part'), 'Use letters, digits and . : / % _ - only.')
    await field(databases, 'Host part').fill('192.0.2.%')
    await field(databases, 'Add a role from the catalogue').selectOption('SELECT')
    await field(databases, 'Add a role from the catalogue').selectOption('INSERT')
    await field(databases, 'Password').fill('fake-pw-2')
    await expectScreen(page, 'database-user-form.png')
    await button(databases, 'Save new user').click()
    await expect(table(page, 'Users of storefront').getByRole('rowheader')).toHaveText(['app_user'])

    const taken = 'A user with this name already exists on the database. Choose another username.'
    await button(databases, 'Add user to storefront').click()
    await field(databases, 'Username').fill('app_user')
    await button(databases, 'Save new user').click()
    await expectToast(page, taken)
    await expectRefused(field(databases, 'Username'), taken)
    await closeToasts(page)
    await button(databases, 'Cancel user form').click()
  })

  await test.step('its connection', async () => {
    const connection = region(page, 'Connection of app_user')
    await button(databases, 'Show connection of app_user').click()
    await expect(
      connection.getByText('mysql://app_user:********@192.0.2.51:3306/storefront', { exact: true })
    ).toBeVisible()
    for (const output of ['Connection string', 'mysql', 'JDBC URL', 'mysql2', 'Environment variables', 'Create script']) {
      await expect(button(connection, `Copy ${output}`)).toBeVisible()
    }
    await expectScreen(page, 'connection-mysql.png')

    await closeToasts(page)
    await button(connection, 'Copy mysql').click()
    await answerIfAsked(page, toast(page, /^Copied\./))
    await expectClipboard(page, "--password='fake-pw-2'")
    await button(databases, 'Hide connection of app_user').click()
  })

  await test.step('the user is edited', async () => {
    await button(databases, 'Edit user app_user').click()
    await expect(field(databases, 'Username')).toHaveValue('app_user')
    await field(databases, 'Username').fill('shop_app')
    await button(databases, 'Save user').click()
    await expect(table(page, 'Users of storefront').getByRole('rowheader')).toHaveText(['shop_app'])
  })

  await test.step('an instance with a database is not deleted', async () => {
    // The notice of a copy made above must not be in the picture of the refusal: whether it is still up depends on time.
    await closeToasts(page)
    await button(page, 'Delete instance').click()
    await confirmDialog(page, 'Delete instance')
    await expectToast(page, 'An application database still uses this instance. Delete the database first.')
    await expect(heading(page, 'Store mysql')).toBeVisible()
    await expectScreen(page, 'instance-delete-refused.png', [], { toasts: true })
    await closeToasts(page)
  })

  await test.step('the user and the database are deleted, then the instance', async () => {
    await button(databases, 'Delete user shop_app').click()
    await confirmDialog(page, 'Delete user')
    await expect(databases.getByText('No users.')).toBeVisible()

    await button(databases, 'Delete database storefront').click()
    await expect(page.getByRole('alertdialog', { name: 'Delete this database?' })).toBeVisible()
    await expectScreen(page, 'database-delete-dialog.png')
    await confirmDialog(page, 'Delete database')
    await expect(databases.getByText('No application databases yet.')).toBeVisible()

    await removeInstance(page, 'Store mysql')
    await removeDatacenter(page, 'Store Falkenstein', ['store-a'])
  })
})

test('MongoDB and Redis have their own names and connection formats', async ({ signedInPage: page }) => {
  const databases = region(page, 'Application databases')

  await test.step('two servers', async () => {
    await addDatacenter(page, 'Format Falkenstein', 'fsn1', [
      { name: 'fmt-a', ip: '192.0.2.61' },
      { name: 'fmt-b', ip: '192.0.2.62' }
    ])
  })

  await test.step('a MongoDB account with its authentication database', async () => {
    await newInstance(page)
    await fillInstance(page, {
      name: 'Format mongo',
      engine: 'MongoDB',
      topology: 'Replica set',
      environments: ['Staging'],
      nodes: [
        { datacenter: 'Format Falkenstein', server: 'fmt-a' },
        { datacenter: 'Format Falkenstein', server: 'fmt-b' }
      ]
    })
    await field(page, 'SRV host').fill('cluster.example.test')
    await saveNewInstance(page, 'Format mongo')

    const accounts = region(page, 'Management accounts')
    await button(accounts, 'Add account').click()
    await field(accounts, 'Username').fill('root_admin')
    await field(accounts, 'Authentication database').fill('admin')
    await field(accounts, 'Add a role from the catalogue').selectOption('root')
    await field(accounts, 'Password').fill('fake-pw-3')
    await button(accounts, 'Save new account').click()
    await expect(table(page, 'Instance accounts')).toContainText('admin')

    const connection = region(page, 'Connection of root_admin')
    await button(accounts, 'Show connection of root_admin').click()
    // The Compass connection string is the same text.
    await expect(
      connection
        .getByText('mongodb://root_admin:********@192.0.2.61,192.0.2.62/?authSource=admin&tls=false', { exact: true })
        .first()
    ).toBeVisible()
    for (const output of [
      'Connection string',
      'mongosh, with the connection string',
      'mongosh, asking for the password',
      'Node.js driver',
      'Mongoose',
      'MongoDB Compass connection string',
      'Environment variable',
      'Environment variables, split',
      'Create script (mongosh)',
      'Connection string (SRV)'
    ]) {
      await expect(button(connection, `Copy ${output}`)).toBeVisible()
    }
    await expectScreen(page, 'connection-mongodb.png')

    await button(databases, 'Add database').click()
    await field(databases, 'Database name').fill('bad name')
    await button(databases, 'Save new database').click()
    await expectRefused(field(databases, 'Database name'), 'Do not use spaces or any of / \\ . " $ * < > : | ?')
    await button(databases, 'Cancel database form').click()
  })

  await test.step('a MongoDB database user with its authentication database', async () => {
    await button(databases, 'Add database').click()
    await field(databases, 'Database name').fill('catalog')
    await button(databases, 'Save new database').click()

    await button(databases, 'Add user to catalog').click()
    await field(databases, 'Username').fill('catalog_app')
    await field(databases, 'Authentication database').fill('admin')
    await button(databases, 'Save new user').click()
    await expect(table(page, 'Users of catalog')).toContainText('admin')

    await button(databases, 'Show connection of catalog_app').click()
    await expect(
      region(page, 'Connection of catalog_app')
        .getByText('mongodb://catalog_app:********@192.0.2.61,192.0.2.62/catalog?authSource=admin&tls=false', { exact: true })
        .first()
    ).toBeVisible()
  })

  await test.step('a Redis database is an index', async () => {
    await createInstance(page, {
      name: 'Format redis',
      engine: 'Redis',
      environments: ['Development'],
      nodes: [{ datacenter: 'Format Falkenstein', server: 'fmt-a' }]
    })

    await button(databases, 'Add database').click()
    await field(databases, 'Database name').fill('abc')
    await button(databases, 'Save new database').click()
    await expectRefused(field(databases, 'Database name'), 'Use a database index from 0 to 15.')
    await field(databases, 'Database name').fill('3')
    await button(databases, 'Save new database').click()
    await expect(heading(databases, '3', 3)).toBeVisible()

    await button(databases, 'Add user to 3').click()
    await field(databases, 'Username').fill('cache_user')
    await field(databases, 'Add a role from the catalogue').selectOption('on ~app:* +@all -@dangerous')
    await field(databases, 'Password').fill('fake-pw-4')
    await button(databases, 'Save new user').click()

    const connection = region(page, 'Connection of cache_user')
    await button(databases, 'Show connection of cache_user').click()
    await expect(connection.getByText('redis://cache_user:********@192.0.2.61:6379/3', { exact: true })).toBeVisible()
    for (const output of ['Connection string', 'redis-cli', 'node-redis', 'ioredis', 'Create script (redis-cli)']) {
      await expect(button(connection, `Copy ${output}`)).toBeVisible()
    }
    await expectScreen(page, 'connection-redis.png')
  })

  await test.step('a Redis Cluster has database 0 only', async () => {
    await link(page, 'Edit instance').click()
    await expect(field(page, 'Name')).toHaveValue('Format redis')
    await field(page, 'Topology').selectOption({ label: 'Redis Cluster' })
    const warning = page.getByRole('alert').filter({ hasText: 'A Redis Cluster has database 0 only.' })
    await expect(warning).toContainText('(3)')
    await expect(field(card(page, 1), 'IP')).toHaveAttribute('placeholder', '192.0.2.61')
    await expectScreen(page, 'instance-redis-cluster-warning.png')
    await button(page, 'Save instance').click()
    await expect(heading(page, 'Format redis')).toBeVisible()
    await expect(region(page, 'Details').getByText('Redis Cluster', { exact: true })).toBeVisible()

    await button(databases, 'Add database').click()
    await expect(field(databases, 'Database name')).toHaveValue('0')
    await field(databases, 'Database name').fill('1')
    await button(databases, 'Save new database').click()
    await expectRefused(field(databases, 'Database name'), 'Use 0: a Redis Cluster has database 0 only.')
    await expectScreen(page, 'database-redis-cluster-refused.png')
    await button(databases, 'Cancel database form').click()
  })

  await test.step('clean up', async () => {
    await removeInstance(page, 'Format redis', ['3'])
    await removeInstance(page, 'Format mongo', ['catalog'])
    await removeDatacenter(page, 'Format Falkenstein', ['fmt-a', 'fmt-b'])
  })
})

test('a subdomain uses database users, new and existing', async ({ signedInPage: page }) => {
  const fqdn = 'shop.db-link.example.test'
  const linked = table(page, `Database users of ${fqdn}`)
  // The panels of a subdomain's users are open from the start.
  const strings = region(region(page, 'Connection of shop_app of shop'), 'Connection strings')
  const taken = 'A user with this name already exists on the database. Choose another username.'

  await test.step('an instance, a registrar, a client and a domain', async () => {
    await addDatacenter(page, 'Link Falkenstein', 'fsn1', [{ name: 'link-a', ip: '192.0.2.71' }])
    await createInstance(page, {
      name: 'Link postgres',
      engine: 'PostgreSQL',
      environments: ['Production'],
      nodes: [{ datacenter: 'Link Falkenstein', server: 'link-a' }]
    })

    await openSection(page, 'Settings')
    await link(page.getByRole('navigation', { name: 'Settings sections' }), 'Registrars').click()
    await link(page, 'New registrar').click()
    await field(page, 'Name').fill('Link Registrar')
    await button(page, 'Save new registrar').click()
    await expect(table(page, 'Registrars')).toContainText('Link Registrar')

    await openSection(page, 'Clients')
    await link(page, 'New client').click()
    await field(page, 'Legal name').fill('Link Client Ltd')
    await button(page, 'Save new client').click()
    await expect(heading(page, 'Link Client Ltd')).toBeVisible()

    await openSection(page, 'Domains')
    await link(page, 'New domain').click()
    await field(page, 'Name').fill('db-link.example.test')
    await page.getByRole('combobox', { name: 'Registrar', exact: true }).fill('Link Registrar')
    await page.getByRole('option', { name: 'Link Registrar', exact: true }).click()
    await page.getByRole('combobox', { name: 'Client', exact: true }).fill('Link Client')
    await page.getByRole('option', { name: 'Link Client Ltd', exact: true }).click()
    await field(page, 'Expires on').fill('2099-01-15')
    await field(page, 'Price (EUR)').fill('12')
    await button(page, 'Save new domain').click()
    await expect(heading(page, 'db-link.example.test')).toBeVisible()
  })

  await test.step('a new subdomain with a new database and user', async () => {
    await button(page, 'Add subdomain').click()
    const subdomain = page.getByRole('group', { name: 'New subdomain', exact: true })
    await field(subdomain, 'Label').fill('shop')
    await field(subdomain, 'Environment').selectOption({ label: 'Production' })
    await button(subdomain, 'Add a new database user').click()

    const user = page.getByRole('group', { name: 'New database user', exact: true })
    await field(user, 'Instance').selectOption({ label: 'Link postgres (PostgreSQL)' })
    await field(user, 'Database').selectOption({ label: 'New database' })
    await field(user, 'Database name').fill('shop')
    await field(user, 'Username').fill('shop_app')
    await field(user, 'Password').fill('fake-pw-5')
    await button(user, 'Save this user').click()
    await expect(subdomain.getByText('shop_app of shop on Link postgres')).toBeVisible()
    await expect(subdomain.getByText('New user and database')).toBeVisible()
    await expectScreen(page, 'domain-subdomain-new-user.png')

    await button(subdomain, 'Save new subdomain').click()
    await expect(heading(page, fqdn, 3)).toBeVisible()
    await expect(linked.getByRole('rowheader')).toHaveText(['shop_app'])
    await expect(strings).toBeVisible()
    await expectScreen(page, 'domain-subdomain-linked-user.png')
  })

  await test.step('a second user made from the subdomain, its name refused once', async () => {
    await button(page, `New database user for ${fqdn}`).click()
    const user = page.getByRole('group', { name: 'New database user', exact: true })
    await field(user, 'Instance').selectOption({ label: 'Link postgres (PostgreSQL)' })
    await field(user, 'Database').selectOption({ label: 'shop' })
    await field(user, 'Username').fill('shop_app')
    await button(user, 'Save new user').click()
    await expectToast(page, taken)
    await expectRefused(field(user, 'Username'), taken)
    await expectScreen(page, 'domain-new-user-refused.png', [], { toasts: true })
    await closeToasts(page)

    await field(user, 'Username').fill('reporting')
    await button(user, 'Save new user').click()
    await expect(linked.getByRole('rowheader')).toHaveText(['reporting', 'shop_app'])
  })

  await test.step('a user is unlinked, then linked again', async () => {
    await button(page, `Unlink user reporting of shop from ${fqdn}`).click()
    await expect(linked.getByRole('rowheader')).toHaveText(['shop_app'])

    await button(page, `Link existing user to ${fqdn}`).click()
    const form = page.getByRole('group', { name: 'Link a database user', exact: true })
    await field(form, 'Instance').selectOption({ label: 'Link postgres (PostgreSQL)' })
    await field(form, 'User').selectOption({ label: 'reporting' })
    await expect(strings).toBeVisible()
    await expectScreen(page, 'domain-link-existing-user.png')
    await button(form, 'Save linked user').click()
    await expect(linked.getByRole('rowheader')).toHaveText(['reporting', 'shop_app'])
  })

  await test.step('the instance says which subdomain uses the database', async () => {
    await link(linked, 'Link postgres').first().click()
    await expect(heading(page, 'Link postgres')).toBeVisible()
    const usedBy = page.getByRole('list', { name: 'Subdomains using shop', exact: true })
    await expect(usedBy.getByRole('link')).toHaveText([fqdn])
    await expect(table(page, 'Users of shop').getByRole('rowheader')).toHaveText(['reporting', 'shop_app'])
    await expectScreen(page, 'instance-database-used-by.png')
    await link(usedBy, fqdn).click()
    await expect(heading(page, 'db-link.example.test')).toBeVisible()
  })

  await test.step('clean up', async () => {
    await button(page, 'Delete domain').click()
    await confirmDialog(page, 'Delete domain')
    await expect(page).toHaveURL(/\/domains$/)

    await removeInstance(page, 'Link postgres', ['shop'])

    await openSection(page, 'Clients')
    await link(page, 'Link Client Ltd').click()
    await button(page, 'Delete client').click()
    await confirmDialog(page, 'Delete client')
    await expect(page).toHaveURL(/\/clients$/)

    await openSection(page, 'Settings')
    await link(page.getByRole('navigation', { name: 'Settings sections' }), 'Registrars').click()
    await button(page, 'Delete registrar Link Registrar').click()
    await confirmDialog(page, 'Delete registrar')
    await expectToast(page, 'Deleted Link Registrar.')

    await removeDatacenter(page, 'Link Falkenstein', ['link-a'])
  })
})

test('each page has its own note', async ({ signedInPage: page }) => {
  const without = button(page, 'Page note')
  const withOne = button(page, 'Page note, this page has one')
  const popup = page.getByRole('dialog', { name: 'Page note', exact: true })
  const text = popup.getByRole('textbox', { name: 'Note text', exact: true })
  const title = (path: string): Locator => heading(popup, `Note ${path}`, 2)
  const saveNote = async (body: string): Promise<void> => {
    await expect(text).toBeEditable()
    await text.fill(body)
    await button(popup, 'Save note').click()
    await expect(popup).toHaveCount(0)
  }

  await test.step('a note is written and the button gets a dot', async () => {
    await openSection(page, 'Instances')
    await expect(page.getByText('No instances found.')).toBeVisible()
    await without.click()
    await expect(title('/instances')).toBeVisible()
    await expect(text).toBeEditable()
    await expect(text).toHaveValue('')
    await expectScreen(page, 'page-note-empty.png')
    await saveNote('Renew the standby before Friday.')
    await expect(withOne).toBeVisible()
    await expectScreen(page, 'page-note-dot.png')
  })

  await test.step('it is edited, and closing without saving keeps it', async () => {
    await withOne.click()
    await expect(text).toHaveValue('Renew the standby before Friday.')
    await saveNote('Standby renewed.')
    await withOne.click()
    await expect(text).toHaveValue('Standby renewed.')
    await text.fill('Draft to throw away.')
    await button(popup, 'Close without saving').click()
    await expect(popup).toHaveCount(0)
    await withOne.click()
    await expect(text).toHaveValue('Standby renewed.')
    await button(popup, 'Close without saving').click()
  })

  await test.step('another page has its own, and an open popup follows until something is typed', async () => {
    await openSection(page, 'Domains')
    await without.click()
    await expect(title('/domains')).toBeVisible()
    await saveNote('Check the renewals.')
    await withOne.click()
    await expect(text).toHaveValue('Check the renewals.')

    await openSection(page, 'Instances')
    await expect(title('/instances')).toBeVisible()
    await expect(text).toHaveValue('Standby renewed.')
    await text.fill('Standby renewed. One thing more.')

    await openSection(page, 'Domains')
    await expect(heading(page, 'Domains')).toBeVisible()
    await expect(page.getByRole('table', { name: 'Domains', exact: true })).toBeVisible()
    await expect(title('/instances')).toBeVisible()
    await expect(text).toHaveValue('Standby renewed. One thing more.')
    await expectScreen(page, 'page-note-stays-with-its-page.png')
    await button(popup, 'Close without saving').click()
  })

  await test.step('a note saved blank is gone', async () => {
    await withOne.click()
    await expect(text).toHaveValue('Check the renewals.')
    await saveNote('')
    await expect(without).toBeVisible()

    await openSection(page, 'Instances')
    await withOne.click()
    await expect(text).toHaveValue('Standby renewed.')
    await saveNote('')
    await expect(without).toBeVisible()
  })
})
