// Created by Cory McCabe
import { projectShortName, type Project } from './model';
import { normalizeProjectKeyword } from './project-keywords';
import { emailAddressAliases } from './email-addresses';

export type EmailProjectContext = {
  subject: string;
  body: string;
  /** HTML reply boundaries can disappear when converting the full thread to text. */
  unquotedBody?: string;
  from: string;
  recipients: string[];
  inboundAddress: string;
};

type Draft = {
  projectId: string | null;
  title: string;
  notes: string;
  steps: string[];
};

const EMAIL_ADDRESS = /[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9.-]+\.[a-z]{2,}/gi;
const DOMAIN = '(?:[a-z0-9-]+\\.)+[a-z]{2,}';
const STANDALONE_DOMAIN = new RegExp(`^${DOMAIN}[/.]?$`, 'i');
const DOMAIN_PATH = new RegExp(`\\b${DOMAIN}/\\S*`, 'gi');

export function emailContentText(value: string, body: boolean) {
  return value
    .split(/\r?\n/)
    .map((line) => line.replace(/^\s*(?:>\s*)+/, '').trim())
    .filter(
      (line) =>
        !body ||
        (!/^(?:from|to|cc|bcc|reply-to|date|sent):/i.test(line) &&
          !STANDALONE_DOMAIN.test(line)),
    )
    .map((line) => line.includes('@') ? line.replace(EMAIL_ADDRESS, ' ') : line)
    .join('\n')
    .replace(/https?:\/\/\S+|www\.\S+/gi, ' ')
    .replace(DOMAIN_PATH, ' ');
}

function textMatches(
  value: string,
  projects: Project[],
  body = false,
): Set<string> {
  const normalized = ` ${normalizeProjectKeyword(emailContentText(value, body))} `;
  const references = new Map<string, Set<string>>();
  for (const project of projects) {
    const keywords = new Set(
      [project.name, projectShortName(project), ...project.aliases]
        .map(normalizeProjectKeyword)
        .filter(Boolean),
    );
    for (const keyword of keywords) {
      const ids = references.get(keyword) || new Set<string>();
      ids.add(project.id);
      references.set(keyword, ids);
    }
  }
  const matches: { ids: Set<string>; start: number; end: number }[] = [];
  for (const [keyword, ids] of references) {
    let offset = 0;
    let start: number;
    while ((start = normalized.indexOf(` ${keyword} `, offset)) !== -1) {
      matches.push({ ids, start, end: start + keyword.length });
      offset = start + 1;
    }
  }
  // "Meta Note Website" is more specific than the overlapping "Meta Note".
  // Separate mentions of those projects still remain separate candidates.
  matches.sort((a, b) => a.start - b.start || b.end - a.end);
  let coveredUntil = -1;
  const result = new Set<string>();
  for (const match of matches) {
    if (match.end <= coveredUntil) continue;
    coveredUntil = match.end;
    for (const id of match.ids) result.add(id);
  }
  return result;
}

function addressMatches(email: EmailProjectContext, projects: Project[]) {
  const addresses = [email.from, ...email.recipients, email.body]
    .flatMap((value) => value.match(EMAIL_ADDRESS) || [])
    .map((address) => address.toLowerCase())
    .filter((address) => !emailAddressAliases(email.inboundAddress).includes(address));
  const domains = addresses.map((address) =>
    address.slice(address.lastIndexOf('@') + 1),
  );
  return new Set(
    projects
      .filter((project) => {
        const keywords = [
          project.name,
          projectShortName(project),
          ...project.aliases,
        ]
          .map((value) => normalizeProjectKeyword(value).replaceAll(' ', ''))
          .filter((value) => value.length >= 3);
        return domains.some((domain) => {
          const labels = [domain, ...domain.split('.').slice(0, -1)].map(
            (value) => normalizeProjectKeyword(value).replaceAll(' ', ''),
          );
          return keywords.some((keyword) => labels.includes(keyword));
        });
      })
      .map((project) => project.id),
  );
}

function intersection(a: Set<string>, b: Set<string>) {
  return new Set([...a].filter((id) => b.has(id)));
}

function choose(
  candidates: Set<string>,
  supporting: Set<string>,
  selected: string | null,
) {
  const supported = intersection(candidates, supporting);
  const finalists = supported.size ? supported : candidates;
  if (finalists.size === 1) return [...finalists][0];
  return selected && finalists.has(selected) ? selected : null;
}

/** Text evidence constrains AI choices; addresses can resolve a textual tie,
 * but never override a clear name or force an assignment on their own. */
export function emailProjectAssignments(
  drafts: Draft[],
  projects: Project[],
  email: EmailProjectContext,
): (string | null)[] {
  const subject = textMatches(email.subject, projects);
  const body = textMatches(email.body, projects, true);
  const addresses = addressMatches(email, projects);
  const allText = new Set([...subject, ...body]);
  return drafts.map((draft) => {
    // A multi-task email may have a general subject and distinct projects in
    // its body. Only accept task-specific evidence also present in the email.
    if (drafts.length > 1) {
      const task = intersection(
        textMatches(
          [draft.title, draft.notes, ...draft.steps].join('\n'),
          projects,
        ),
        allText,
      );
      if (task.size === 1) return [...task][0];
      if (
        draft.projectId &&
        body.has(draft.projectId) &&
        (!task.size || task.has(draft.projectId))
      )
        return draft.projectId;
      if (task.size) return choose(task, addresses, draft.projectId);
    }
    if (subject.size) {
      const supported = intersection(subject, body);
      return choose(
        supported.size ? supported : subject,
        addresses,
        draft.projectId,
      );
    }
    if (body.size) return choose(body, addresses, draft.projectId);
    // Keep semantic inference available when no project is actually named.
    return draft.projectId;
  });
}
