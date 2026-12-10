import { MobileApiError } from './wallet-auth.mjs';

export function validateAgreement(value) {
  const invalid = () => {
    throw new MobileApiError(400, 'invalid_agreement',
      'Provide a title of up to 120 characters, completion criteria of up to 4000 characters, and an optional YYYY-MM-DD due date in UTC.');
  };
  if (!value || value.version !== 1 || typeof value.title !== 'string' ||
      typeof value.completionCriteria !== 'string') invalid();
  const title = value.title.trim();
  const completionCriteria = value.completionCriteria.trim();
  const dueDate = value.dueDate ?? null;
  if (!title || title.length > 120 || /[\r\n\u0000]/.test(title) ||
      !completionCriteria || completionCriteria.length > 4000 || completionCriteria.includes('\0')) invalid();
  if (dueDate !== null) {
    if (typeof dueDate !== 'string' || !/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(dueDate) ||
        dueDate.startsWith('0000')) invalid();
    const date = new Date(`${dueDate}T00:00:00.000Z`);
    if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== dueDate) invalid();
  }
  return { version: 1, title, completionCriteria, dueDate };
}
