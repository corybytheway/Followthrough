// Created by Cory McCabe
import { authenticateScheduler } from '@/lib/calendar-background';
import { calendarConfig } from '@/lib/calendar-store';
import {
  refreshWorkspaceSuggestions,
  suggestionsAvailable,
} from '@/lib/suggestion-store';
export async function POST(request: Request) {
  try {
    const config = calendarConfig();
    await authenticateScheduler(request, config);
    const owner = config.CALENDAR_BACKGROUND_OWNER_ID;
    if (owner && suggestionsAvailable(owner)) {
      await refreshWorkspaceSuggestions(owner);
    }
    return Response.json(
      { ok: true },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch (error) {
    return Response.json(
      { ok: false },
      { status: (error as { status?: number }).status || 500 },
    );
  }
}
