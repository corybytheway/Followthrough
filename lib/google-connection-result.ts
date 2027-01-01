// Created by Cory McCabe
/** Consume OAuth outcome parameters once while retaining unrelated URL state. */
export function googleConnectionResult(location: URL) {
  const calendar = location.searchParams.get('calendar');
  location.searchParams.delete('gmail');
  location.searchParams.delete('calendar');
  if (!calendar) return null;
  const connected = calendar === 'connected';
  return {
    connected,
    message: connected
      ? 'Google connected. Select the calendars that should block task time.'
      : 'Google connection was not completed. Try connecting again in Settings.',
  };
}
