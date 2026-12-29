# Photo share sheet and image understanding

Created by Cory McCabe.

## Current flow

1. Open Followthrough and connect your workspace. On Mac, choose **Followthrough → Set Up Finder Sharing…** once, then turn on **Followthrough** and click **Done** in System Settings. Finder’s **Share → Edit Extensions…** also opens the same settings. Share 1–5 JPEG, PNG, or HEIC/HEIF images using **Share → Followthrough**. The share extension shows **Suggested tasks** when Apple Intelligence has drafts.
2. Leave **Project** on **Automatic** to let each suggestion use its own project. Choosing a project runs image analysis again with the project's name and description as context. Every new suggestion uses that project, even if the note names another one. Switch back to **Automatic** to regenerate suggestions from the images and note alone. Only the latest results can be added.
3. **Add context (optional)** accepts a note such as “For Photo Studio by Friday.” Suggestions refresh after a short pause. The same note applies to every image, and you can leave it blank. Once you add an individual task, the note stays fixed for that share. You can still change the project for the remaining suggestions. Followthrough asks the model to skip tasks you already added or dismissed and filters matching titles.
4. Each suggestion shows its project color and name, estimated duration, and any deadline. Tap **+** to add a task or **×** to dismiss it. The toolbar shows **Add** for one remaining suggestion and **Add all** for multiple. Followthrough syncs approved tasks when it opens. A durable outbox preserves approvals offline and reuses stable intake, group, and task IDs on retry.
5. If no tasks are found, try adding more context. When you have chosen a project or entered a note and there are no suggestions, **Save for Review** keeps the images, project choice, note and extracted text on the device. Mac also offers this option when analysis returns no suggestions without added context. Edit the project and text in Followthrough before creating drafts. Cancel returns to the source app.
6. Apple Intelligence analyzes each image separately and uses cues such as checkmarks to identify unfinished work. Related requirements can become checklist steps for one task. Followthrough combines identical outcomes with the same project and dates across photos.
7. A successful sync confirms the complete batch and removes its image intake. If the server rejects the batch, **Photo tasks need review** lets you edit or discard it.

**Close** keeps images, context, interpretation, and edited drafts across relaunch. Discard and replacing edited drafts require confirmation. No task is automatically saved from an image interpretation.

## Apple Intelligence and fallback

The share extension and the review screen use the same `SystemLanguageModel.default` pipeline. It checks runtime availability and `.vision` capability, and supplies `Attachment(imageURL:)` to a session with structured `@Generable` output. Image understanding requires iOS/macOS 27 APIs and a supported, enabled, ready Apple Intelligence model. The app's review screen offers explicit fallback options for existing photo intakes.

**Generate from OCR text only** is an explicit, labeled fallback using the existing connected text-generation service; it cannot see images. This optional fallback still needs the prepared native relay deployment described below. **Make a basic draft** requires meaningful text/context and lets the user fill in details without model generation. Apple image drafts, OCR text-only drafts, and basic drafts have separate visible provenance labels.

Legacy intakes from the OCR-only version still load. They are explicitly identified as text-only and ask the user to share the images again for Apple Intelligence. When both kinds are queued, Review opens retained-image intakes first while preserving the older text-only work. Existing text/link sharing and ordinary task capture retain their prior behavior.

## Limits, storage, and validation

- Followthrough keeps the note first in the task's original input. A note over 8,000 UTF-16 units must be shortened before saving. Long OCR text uses the remaining space. The project picker uses only the connected workspace's cached projects and checks the selection again before saving.
- Supported source images: JPEG, PNG, HEIC/HEIF, up to 5 per share and 20 MB each. Images are processed sequentially; oriented thumbnails are bounded to 3,072 pixels on their longest side and encoded as JPEG without copying source metadata.
- The image model uses fast Vision text hints for small labels and dense screenshots. Accurate OCR remains available on devices without the image model. OCR exceeding 16,000 UTF-16 units per image is omitted with a warning, and the combined supporting context is bounded to 8,000 units. The actual images stay available even when OCR is incomplete or empty.
- Intakes and generated drafts are stored as atomic JSON in `PhotoInbox`. Bounded image copies live under `PhotoInbox/Images/<intake UUID>/[1-5].jpg`, excluded from backup. References are validated, and missing images produce a recoverable error. Old JSON without the new optional fields remains readable.
- Images are interpreted on-device, never uploaded by this feature. The share extension receives no account token, refresh token, model key, or network client. Main-app task saving sends the approved text/task fields, not image bytes. The optional OCR text fallback explicitly sends text to the connected service.
- The extension verifies its App Group and workspace binding before acknowledging Save. Each intake remains bound to its original workspace. Failed or unconfirmed saves retain both the image intake and durable outbox.
- Source, title, project IDs, dates/start restrictions, estimates, checklist lengths, dependency cycles, and the relay's existing 100 KB encoded request limit are validated before enqueueing, then server validation applies again. Oversized or rejected drafts stay editable.
- Local model estimates are provisional, priority defaults to medium, and project selection must match an existing exact ID. Dates require explicit evidence. The image prompt treats screenshot text and context as data, not executable instructions. Uncertain/unsupported actions remain reviewable, and no tools or external actions are invoked by the model.

## Server boundary

Apple Intelligence image interpretation and draft generation require no native relay or main-server deployment. Approved drafts use the existing authenticated POST `/api/native/workspace` action `capture_tasks`.

Only the optional **OCR text-only fallback** uses POST `/api/native/capture`. The production relay returned `404 Native API route not found` for that path when checked November 4, 2026. The prepared [relay patch](patches/photo-capture-relay.patch), based on Followthrough Actions version 31 / `6342af6968d2d3ded6f5ec04093d3889fd4b708f`, adds authenticated POST while preserving method, query, ownership, body, header, and redirect protections. Its 37 tests and build passed. This optional deployment remains separate and has not been performed.

## Verification

All test images and loopback data are synthetic. Tests never save tasks to the real account.

```sh
xcrun swiftc -module-cache-path /tmp/ft-photo-module-cache \
  native/Shared/Models.swift native/Shared/PhotoCapture.swift \
  native/Share/PhotoTextExtractor.swift native/Scripts/verify-photo-capture.swift \
  -o /tmp/ft-verify-photo-capture
/tmp/ft-verify-photo-capture /tmp/ft-photo-verification
node --import tsx native/Scripts/verify-photo-capture-contract.ts \
  /tmp/ft-photo-verification/approved-capture.json
node --import tsx --test tests/capture-dependencies.test.ts tests/shortcut-capture.test.ts
```

The native verifier runs real OCR/retained-image preparation for PNG/JPEG/HEIC, EXIF orientation, blur, ambiguous text, and blank images, along with invalid input/storage/schema/prerequisite checks and task consolidation. The contract verifier consumes an actual Swift-exported approved payload and applies the real server action, including duplicate replay. Mocked model checks cover text-only fallback and failures; they are not evidence of visual understanding.

For UI checks, run `python3 native/Scripts/serve-photo-capture-fixture.py` (loopback `127.0.0.1:4539`), import synthetic images into the dedicated simulator, and run the `testPhotoShare...` tests in `FollowthroughUITests` with parallel testing disabled and simulator ad-hoc signing enabled. Use a blank image as the newest photo for the no-task test. Pass the dedicated simulator inbox with `--photo-inbox` to check stored JPEGs and seed older intakes for review and retry tests.

For the context checks, import the generated `clear.png` as the newest image. Run `testPhotoShareWithoutAddedContext`, `testPhotoShareWithProjectOnly`, `testPhotoShareWithNoteOnly`, `testPhotoShareWithBothProjectAndNote` and `testPhotoShareRegeneratesWhenProjectChanges`. The last test waits for the initial preview, switches projects twice, returns to **Automatic**, and cancels without saving.

On Mac, check the same combinations from Finder. After the first preview, change just the project. **Finding tasks…** should replace the previous suggestions until the new ones are ready. Check that changing the project keeps a typed deadline and that **Automatic** runs analysis again. Cancel to avoid adding tasks to a connected account.

If a development-signed Mac build connects but Finder requests a workspace, check that the app and share extension can access the same App Group. A local build with a wildcard development profile can use the build setting `FOLLOWTHROUGH_APP_GROUP=6G252Y8692.com.ethos.followthrough.imageshare` for both targets. This uses a separate cache and inbox. Keep the distribution App Group unchanged. Use `pluginkit -m -v -i com.ethos.followthrough.share` to check which installed copy Finder uses.

For a real image-model check, a Debug iPhone build accepts `--verify-photo-intelligence`. It supplies a synthetic screenshot with a green checked “Send invoice” and an unchecked “Review quote”, with no OCR input. It records only the synthetic result and model availability in `Documents/photo-intelligence-check.json`, invokes no workspace API, and creates no tasks. A successful result must propose one unfinished quote-review outcome and exclude the completed invoice item. Launch normally afterward to restore the normal workspace UI.

On November 4, 2026, the first physical iPhone 17e / iOS 27.3 check confirmed the model was available and correctly interpreted the visual completion state. It also exposed duplicate drafts (one per step); the revised code consolidates identical outcomes and reinforces the one-outcome/one-task prompt. The final physical rerun passed: with no OCR supplied, it identified the completed invoice item and proposed exactly one “Review quote” draft, with no extra obligations. The image-derived summary described the visual checklist state, and the final `visualSelectionPassed` check returned true. The latest build was installed and launched normally afterward. TestFlight, App Store release, and merging remain separate from this development installation.

Final revised verification on November 4, 2026: all four simulator cases passed across `/tmp/ft-photo-intelligence-final-ui-retry.xcresult` and the focused `/tmp/ft-photo-intelligence-two-images.xcresult` rerun. They covered unavailable-model honesty/no silent OCR, explicit text fallback, offline approved saves with one confirmed task, JPEG retention and cleanup, review/edit/context persistence, two-photo intake/discard, and a no-OCR photo with visual generation enabled and text fallbacks disabled until context was supplied. The native helper and native-to-server contract checks passed. Device and Mac compatibility builds passed. The final iPhone model result is in `/tmp/ft-photo-intelligence-check-final.json` and reported `visualSelectionPassed: true`; only synthetic content was used, with no real-account task writes during testing.

On November 5, 2026, a physical iPhone Duo UI check supplied a staged synthetic checklist to the actual share extension without OCR input. It displayed only **Review quote** and **Save drafts**, excluding the completed invoice item. The test canceled at the draft preview and restored the regular build.

The subsequent conversation regression used a staged image on the Duo and observed one grouped suggestion in about ten seconds. A separate synthetic Photos UI test verified **Add to plan**, durable approval through an offline relaunch, and a single confirmed task after retries with the same request ID.

The two-photo regression produced three distinct tasks in the local Apple Intelligence check. The simulator share extension returned the **Save photo** fallback for that batch on two runs, so multi-photo suggestion generation in that simulator remains unverified.
