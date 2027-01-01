// Created by Cory McCabe
import { nativeStoreRoute } from '@/lib/native-store';
import { requireOwner, jsonBody, fail } from '@/lib/http';
import { object, text, InputError } from '@/lib/validation';
import { readWorkspace } from '@/lib/store';
import { createTaskHandoff, resolveHandoffAssistant } from '@/lib/task-handoff';
export const POST = nativeStoreRoute(handlePOST);

async function handlePOST(request: Request) {
  try {
    const owner = await requireOwner(request, true),
      input = object(await jsonBody(request));
    // Reuse the authenticated handoff route already allowed by the native relay.
    // Do not generate an assistant brief or a private completion link for Basecamp.
    if (input.basecamp !== undefined) {
      const { basecampResponse } = await import('@/lib/basecamp');
      return await basecampResponse(owner, input.basecamp);
    }
    const { workspace } = await readWorkspace(owner);
    const task = workspace.tasks.find(
      (task) => task.id === text(input.id, 'Task ID', 100, true),
    );
    if (!task || task.updatedAt !== input.expectedUpdatedAt)
      throw Object.assign(
        new InputError('This task changed. Reopen it before handing it off.'),
        { status: 409 },
      );
    const assistant = resolveHandoffAssistant(task, workspace.settings, input.assistant);
    if (assistant instanceof Response) {
      if (input.supportsAssistantChooser !== true)
        throw Object.assign(
          new InputError('Update Followthrough or turn off “Ask every time” in web settings to hand off this task.'),
          { status: 409 },
        );
      return assistant;
    }
    if (assistant === 'gemini_ai_studio' &&
        (!Array.isArray(input.supportedAssistants) || !input.supportedAssistants.includes('gemini_ai_studio')))
      throw Object.assign(
        new InputError('Update Followthrough to use Gemini (AI Studio).'),
        { status: 409 },
      );
    return Response.json(await createTaskHandoff(owner, workspace, task, assistant), {
      headers: {
        'Cache-Control': 'no-store',
        'Referrer-Policy': 'no-referrer',
        'X-Robots-Tag': 'noindex, nofollow',
      },
    });
  } catch (error) {
    return fail(error);
  }
}
