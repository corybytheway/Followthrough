// Created by Cory McCabe
import { InputError } from './validation';

export type Account = { id: string; name: string };
export type Board = {
  id: string;
  projectId: string;
  name: string;
  title: string;
};
export type PreferredBoard = {
  accountId: string;
  boardId: string;
  projectId: string;
  name: string;
  column: string;
};
export const isIOSApp = (name: string) =>
  name.trim().replace(/\s+/g, ' ').toLowerCase() === 'ios app';
export type Destination = {
  accountId: string;
  projectId: string;
  cardId: string;
};
export type Tokens = {
  access: string;
  refresh: string;
  expires: number;
};
export type Credentials = Tokens & {
  accounts: Account[];
  identity: string;
  preferred?: PreferredBoard;
};
export type App = { clientId: string; clientSecret: string; callback: string };
type Recording = { id: number; title: string; type: string; status: string };
export type Card = Recording & {
  bucket: { id: number; name: string };
  parent: Recording;
  completed: boolean;
  content: string | null;
  due_on: string | null;
  updated_at: string;
  steps: { id: number; title: string; completed: boolean; status?: string }[];
  subtasks_count: number;
};
export type CardFields = { title?: string; content?: string; due_on?: string };
const launchpad = 'https://launchpad.37signals.com/authorization';
const api = 'https://3.basecampapi.com/';
const agent = 'Followthrough (hello@ethosapps.dev)';

export function id(value: unknown): string {
  if (
    (typeof value !== 'string' && typeof value !== 'number') ||
    !/^[1-9]\d{0,18}$/.test(String(value)) ||
    (typeof value === 'number' && !Number.isSafeInteger(value))
  )
    throw new InputError('Invalid Basecamp identifier.');
  return String(value);
}

export function cardUrl(d: Destination) {
  return (
    'https://3.basecamp.com/' +
    id(d.accountId) +
    '/buckets/' +
    id(d.projectId) +
    '/card_tables/cards/' +
    id(d.cardId)
  );
}

export class ProviderError extends InputError {
  // A rejected replay says nothing about whether the original create landed.
  replayFailed = false;

  get createRejected() {
    return (
      !this.replayFailed &&
      this.httpCode >= 400 &&
      this.httpCode < 500 &&
      this.httpCode !== 408 &&
      this.httpCode !== 409
    );
  }

  constructor(
    readonly httpCode: number,
    readonly retryAfterSeconds = 0,
  ) {
    super(
      httpCode === 401
        ? 'Reconnect Basecamp to continue.'
        : httpCode === 403
          ? 'Your Basecamp account cannot perform this action.'
          : httpCode === 404
            ? 'Basecamp couldn’t find this item. Check the link and project access.'
            : httpCode === 429
              ? 'Basecamp is busy. Try again later.'
              : httpCode === 422
                ? 'Basecamp declined the change. Check the card, title and destination.'
                : 'Couldn’t reach Basecamp. Check the card before retrying.',
    );
    // Reserve 401 for the Followthrough session, not the upstream provider.
    this.status = httpCode === 401 ? 409 : 502;
  }
}

async function request(url: string, options: RequestInit, access?: string) {
  const headers = new Headers(options.headers);
  headers.set('User-Agent', agent);
  headers.set('Accept', 'application/json');
  if (access) headers.set('Authorization', 'Bearer ' + access);
  let result: Response;
  try {
    result = await fetch(url, {
      ...options,
      headers,
      redirect: 'error',
      signal: AbortSignal.timeout(10000),
    });
  } catch {
    throw new ProviderError(0);
  }
  if (!result.ok && result.status !== 304)
    throw new ProviderError(
      result.status,
      Number(result.headers.get('Retry-After')) || 0,
    );
  return result;
}

async function json<T>(response: Response): Promise<T> {
  try {
    return (await response.json()) as T;
  } catch {
    throw new ProviderError(0);
  }
}

export function authorizeUrl(app: App, state: string) {
  return (
    launchpad +
    '/new?' +
    new URLSearchParams({
      response_type: 'code',
      client_id: app.clientId,
      redirect_uri: app.callback,
      state,
    })
  );
}

export async function getTokens(
  app: App,
  grant: { code: string } | { refresh: string },
): Promise<Tokens> {
  const body = new URLSearchParams({
    client_id: app.clientId,
    client_secret: app.clientSecret,
    ...('code' in grant
      ? {
          grant_type: 'authorization_code',
          code: grant.code,
          redirect_uri: app.callback,
        }
      : { grant_type: 'refresh_token', refresh_token: grant.refresh }),
  });
  const result = await json<{
    access_token: string;
    refresh_token?: string;
    expires_in: number;
  }>(await request(launchpad + '/token', { method: 'POST', body }));
  const refresh =
    result.refresh_token || ('refresh' in grant ? grant.refresh : '');
  if (!result.access_token || !refresh || !(result.expires_in > 0))
    throw new ProviderError(401);
  return {
    access: result.access_token,
    refresh,
    expires: Date.now() + result.expires_in * 1000,
  };
}

export async function authorize(app: App, code: string): Promise<Credentials> {
  const tokens = await getTokens(app, { code });
  const info = await json<{
    identity: { id: number };
    accounts: { id: number; product: string; name: string; href: string }[];
  }>(await request(launchpad + '.json', {}, tokens.access));
  const accounts = info.accounts
    .filter(
      (a) =>
        a.product === 'bc3' && a.href.replace(/\/$/, '') === api + id(a.id),
    )
    .map((a) => ({ id: id(a.id), name: a.name }));
  if (!accounts.length)
    throw new InputError('No Basecamp accounts were available.');
  return { ...tokens, accounts, identity: id(info.identity.id) };
}

export class Basecamp {
  private readonly base: string;
  private readonly access: string;
  private keysHonored = false;
  get supportsReplay() {
    return this.keysHonored;
  }
  constructor(credentials: Credentials, accountId: string) {
    if (!credentials.accounts.some((a) => a.id === id(accountId)))
      throw new InputError('Choose a connected Basecamp account.');
    this.base = api + id(accountId) + '/';
    this.access = credentials.access;
  }

  private async list<T>(path: string) {
    const collection = this.base + path;
    const items: T[] = [];
    let url = collection;
    for (let page = 0; page < 30; page++) {
      const response = await request(url, {}, this.access);
      items.push(...(await json<T[]>(response)));
      const next = response.headers
        .get('Link')
        ?.match(/<([^>]+)>;\s*rel="next"/i)?.[1];
      if (!next) return items;
      // Never forward a bearer token to an arbitrary link or another account.
      if (!next.startsWith(collection + '?'))
        throw new InputError('Invalid Basecamp page link.');
      url = next;
    }
    throw new InputError('This Basecamp list is too large to load safely.');
  }

  async boards(): Promise<Board[]> {
    const projects = await this.list<{
      id: number;
      name: string;
      dock: { id: number; title: string; enabled: boolean; name: string }[];
    }>('projects.json');
    return projects.flatMap((p) =>
      p.dock
        .filter((tool) => tool.name === 'kanban_board' && tool.enabled)
        .map((board) => ({
          id: id(board.id),
          projectId: id(p.id),
          title: board.title,
          name: p.name + ' · ' + board.title,
        })),
    );
  }

  async destination(boardId: string, iosTriage = false) {
    const response = await request(
      this.base + 'card_tables/' + id(boardId) + '.json',
      {},
      this.access,
    );
    this.keysHonored = response.headers.get('Idempotency-Key-Honored') === '?1';
    const table = await json<
      Recording & { bucket: { id: number; name: string }; lists: Recording[] }
    >(response);
    if (
      id(table.id) !== boardId ||
      table.status !== 'active' ||
      table.type !== 'Kanban::Board'
    )
      throw new InputError('Choose an active Card Table.');
    const open = table.lists.filter(
      (l) => l.status === 'active' && l.type === 'Kanban::Column',
    );
    const triage = table.lists.find(
      (l) => l.status === 'active' && l.type === 'Kanban::Triage',
    );
    if (iosTriage && !isIOSApp(table.title))
      throw new InputError('Choose the iOS App Card Table for this workspace.');
    const namedTriage = open.filter(
      (l) => l.title.trim().toLowerCase() === 'triage',
    );
    const column = iosTriage
      ? (triage ?? (namedTriage.length === 1 ? namedTriage[0] : undefined))
      : (open.find((l) => l.title.trim().toLowerCase() === 'upcoming') ??
        triage ??
        open[0]);
    if (iosTriage && !column)
      throw new InputError(
        'The iOS App table needs an active Triage column. No card was sent.',
      );
    if (!column) throw new InputError('The Card Table has no open column.');
    return {
      projectId: id(table.bucket.id),
      project: table.bucket.name,
      board: table.title,
      column: column.title,
      columnId: id(column.id),
    };
  }

  async card(d: Destination, etag?: string | null) {
    const response = await request(
      this.base + 'card_tables/cards/' + id(d.cardId) + '.json',
      { headers: etag ? { 'If-None-Match': etag } : {} },
      this.access,
    );
    this.keysHonored = response.headers.get('Idempotency-Key-Honored') === '?1';
    if (etag && response.status === 304) return null;
    const card = await json<Card>(response);
    if (
      card.type !== 'Kanban::Card' ||
      id(card.id) !== d.cardId ||
      id(card.bucket.id) !== d.projectId ||
      card.status !== 'active'
    )
      throw new InputError(
        'The card moved to another project or is no longer active.',
      );
    if (typeof card.completed !== 'boolean')
      throw new InputError(
        'Basecamp did not return the card’s completion status.',
      );
    return { card, etag: response.headers.get('ETag') };
  }

  async steps(card: Card) {
    if (card.steps && card.steps.length === card.subtasks_count)
      return card.steps;
    return this.list<Card['steps'][number]>(
      'recordings/' + id(card.id) + '/subtasks.json',
    );
  }

  private async write(path: string, fields: object, createKey?: string) {
    const create = !path.endsWith('/completion.json');
    const headers = new Headers({
      'Content-Type': 'application/json; charset=utf-8',
    });
    if (create)
      headers.set(
        'Idempotency-Key',
        JSON.stringify(createKey ?? crypto.randomUUID()),
      );
    const send = () =>
      request(
        this.base + path,
        { method: 'POST', headers, body: JSON.stringify(fields) },
        this.access,
      );
    let response: Response;
    try {
      response = await send();
    } catch (error) {
      // Basecamp only permits an automatic replay after confirming key support.
      // Keep the same key and body, and leave an ambiguous outcome for review.
      if (
        !create ||
        !this.keysHonored ||
        !(error instanceof ProviderError) ||
        ![0, 500, 502, 503, 504].includes(error.httpCode) ||
        error.retryAfterSeconds
      )
        throw error;
      await new Promise((resolve) => setTimeout(resolve, 500));
      try {
        response = await send();
      } catch (retryError) {
        if (retryError instanceof ProviderError) retryError.replayFailed = true;
        throw retryError;
      }
    }
    this.keysHonored = response.headers.get('Idempotency-Key-Honored') === '?1';
    return response;
  }
  async create(columnId: string, fields: CardFields) {
    const card = await json<Card>(
      await this.write(
        'card_tables/lists/' + id(columnId) + '/cards.json',
        fields,
      ),
    );
    return id(card.id);
  }
  async addStep(cardId: string, title: string, key: string) {
    const step = await json<{ id: number; completed: boolean }>(
      await this.write(
        'recordings/' + id(cardId) + '/subtasks.json',
        { title },
        key,
      ),
    );
    return { id: id(step.id), completed: step.completed };
  }
  async setStepCompletion(stepId: string, done: boolean) {
    const path = 'subtasks/' + id(stepId) + '/completion.json';
    if (done) await this.write(path, {});
    else await request(this.base + path, { method: 'DELETE' }, this.access);
  }
}
