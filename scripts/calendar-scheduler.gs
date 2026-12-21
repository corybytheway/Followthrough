// Created by Cory McCabe
// Private Google Apps Script. Configure SITES_GATEWAY_TOKEN, SCHEDULER_KEY,
// and EMAIL_WEBHOOK_KEY in Project Settings > Script Properties. Never paste
// keys into this source.
function syncFollowthrough() {
  const lock = LockService.getScriptLock();
  if (!lock.tryLock(1000)) return;
  try {
    const properties = PropertiesService.getScriptProperties();
    const gateway = properties.getProperty('SITES_GATEWAY_TOKEN');
    const key = properties.getProperty('SCHEDULER_KEY');
    if (!gateway || !key)
      throw new Error('Configure Followthrough Script Properties first.');
    const response = UrlFetchApp.fetch(
      'https://followthrough.link/api/calendars/background',
      {
        method: 'post',
        contentType: 'application/json',
        payload: '{}',
        headers: {
          'OAI-Sites-Authorization': 'Bearer ' + gateway,
          'x-followthrough-scheduler-key': key,
        },
        followRedirects: false,
        muteHttpExceptions: true,
      },
    );
    const status = response.getResponseCode();
    if (status !== 200 && status !== 202)
      throw new Error(
        'Followthrough sync returned HTTP ' +
          status +
          '. Check Calendar connections.',
      );
    let result;
    try {
      result = JSON.parse(response.getContentText());
    } catch (_) {
      throw new Error(
        'Unexpected Followthrough response. Check scheduler access.',
      );
    }
    if (result.ok !== true)
      throw new Error(
        'Followthrough could not sync. Check Calendar connections.',
      );
    console.log(
      result.skipped
        ? 'Sync skipped: paused, recent, or already running.'
        : 'Calendar sync completed.',
    );
  } finally {
    lock.releaseLock();
  }
}

// Runs independently so Gmail latency cannot delay the calendar timer.
function refreshFollowthroughSuggestions() {
  const { SITES_GATEWAY_TOKEN: gateway, SCHEDULER_KEY: key } =
    readSuggestionScriptProperties_();
  if (!gateway || !key)
    throw new Error('Configure Followthrough Script Properties first.');
  const started = Date.now();
  const attempts = 3;
  for (let attempt = 1; attempt <= attempts; attempt++) {
    let response;
    try {
      response = UrlFetchApp.fetch(
        'https://followthrough.link/api/suggestions/background',
        {
          method: 'post',
          contentType: 'application/json',
          payload: '{}',
          headers: {
            'OAI-Sites-Authorization': 'Bearer ' + gateway,
            'x-followthrough-scheduler-key': key,
          },
          followRedirects: false,
          muteHttpExceptions: true,
        },
      );
    } catch (error) {
      const kind = suggestionsFetchFailure_(error);
      if (kind === 'transport' && attempt < attempts) {
        console.warn(
          'Suggestions refresh: URL Fetch transport error on attempt ' +
            attempt + '; retrying.',
        );
        Utilities.sleep(attempt * 1000);
        continue;
      }
      // Do not log provider exceptions: they may contain URLs or credentials.
      throw new Error(
        'Suggestions refresh failed: URL Fetch ' + kind +
          ' error on attempt ' + attempt +
          '. Calendar sync runs independently.',
      );
    }
    const status = response.getResponseCode();
    if (status === 409) {
      console.log('Suggestions refresh skipped: already running (HTTP 409).');
      return;
    }
    if (status === 200) {
      let result;
      try {
        result = JSON.parse(response.getContentText());
      } catch (_) {
        throw new Error(
          'Suggestions refresh returned invalid JSON (HTTP 200). Check scheduler access.',
        );
      }
      if (!result || result.ok !== true)
        throw new Error(
          'Suggestions refresh did not confirm success (HTTP 200). Check scheduler access.',
        );
      console.log(
        'Suggestions refresh completed: HTTP 200, attempt ' + attempt +
          ', ' + (Date.now() - started) + ' ms.',
      );
      return;
    }
    if (
      (status === 408 || status === 429 || (status >= 500 && status <= 599)) &&
      attempt < attempts
    ) {
      console.warn(
        'Suggestions refresh: HTTP ' + status +
          ' on attempt ' + attempt + '; retrying.',
      );
      Utilities.sleep(attempt * 1000);
      continue;
    }
    throw new Error(
      'Suggestions refresh failed: HTTP ' + status +
        ' on attempt ' + attempt + '. Calendar sync runs independently.',
    );
  }
}

function suggestionsFetchFailure_(error) {
  const message = String((error && error.message) || error);
  if (/quota|too many times|too much computer time|limit exceeded/i.test(message))
    return 'quota';
  if (/permission|authoriz|access denied/i.test(message))
    return 'authorization';
  if (
    /server error occurred|server (?:is )?(?:temporarily )?(?:not available|unavailable)|address unavailable|timeout|timed? out|DNS error|connection (?:reset|refused)|socket/i.test(message)
  ) return 'transport';
  return 'service';
}

function readSuggestionScriptProperties_() {
  const maxAttempts = 3;
  for (let attempt = 1; ; attempt++) {
    try {
      const properties = PropertiesService.getScriptProperties();
      return {
        SITES_GATEWAY_TOKEN: properties.getProperty('SITES_GATEWAY_TOKEN'),
        SCHEDULER_KEY: properties.getProperty('SCHEDULER_KEY'),
      };
    } catch (error) {
      const message = String((error && error.message) || error);
      if (
        attempt === maxAttempts ||
        !/\breading from storage[.\s]+error code INTERNAL\b/i.test(message)
      ) {
        throw error;
      }
      console.warn(
        'Suggestions refresh: temporary Script Properties read failure; retrying.',
      );
      Utilities.sleep(attempt * 500);
    }
  }
}

function installFollowthroughScheduler() {
  syncFollowthrough();
  const existing = ScriptApp.getProjectTriggers().filter(function (trigger) {
    return ['syncFollowthrough','refreshFollowthroughSuggestions'].includes(trigger.getHandlerFunction());
  });
  existing.forEach(function (trigger) {
    ScriptApp.deleteTrigger(trigger);
  });
  ScriptApp.newTrigger('syncFollowthrough')
    .timeBased()
    .everyMinutes(1)
    .create();
  ScriptApp.newTrigger('refreshFollowthroughSuggestions').timeBased().everyMinutes(5).create();
  console.log('Calendar timer: every minute; independent suggestion timer: every five minutes.');
}

// A calendar click loads this inert page first. Its browser script immediately
// submits POST, so ordinary link-preview GET requests cannot change a task.
function doGet(event) {
  const input = calendarActionInput_(event && event.parameter);
  if (!input)
    return actionPage_(
      'Link unavailable',
      'This Followthrough task link is invalid.',
      true,
    );
  const endpoint = ScriptApp.getService()
    .getUrl()
    .replace(
      /^https:\/\/script\.google\.com\/(?:a\/[^/]+\/)?macros\//,
      'https://script.google.com/macros/',
    );
  const fields = Object.keys(input)
    .map(function (key) {
      return (
        '<input type="hidden" name="' +
        escapeHtml_(key) +
        '" value="' +
        escapeHtml_(input[key]) +
        '">'
      );
    })
    .join('');
  return HtmlService.createHtmlOutput(
    '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>Followthrough</title></head><body>' +
      '<main>' + actionMark_() + '<h1>Updating Followthrough…</h1>' +
      '<p>This task action will finish automatically.</p>' +
      '<form id="task-action" method="post" action="' +
      escapeHtml_(endpoint) +
      '">' +
      fields +
      '</form></main>' +
      actionStyle_() +
      '<script>document.getElementById("task-action").submit();</script></body></html>',
  ).setTitle('Followthrough');
}

function doPost(event) {
  const parameters = event && event.parameter;
  if (parameters && parameters.email_webhook === '1')
    return relayEmailWebhook_(event);
  const input = calendarActionInput_(parameters);
  if (!input)
    return actionResponse_(
      parameters,
      'Link unavailable',
      'This Followthrough task link is invalid.',
      true,
      {
        ok: false,
        error: 'This Followthrough task link is invalid.',
      },
    );
  try {
    const properties = PropertiesService.getScriptProperties();
    const gateway = properties.getProperty('SITES_GATEWAY_TOKEN');
    const key = properties.getProperty('SCHEDULER_KEY');
    if (!gateway || !key) throw new Error('Followthrough is not configured.');
    const response = UrlFetchApp.fetch(
      'https://followthrough.link/api/calendars/action',
      {
        method: 'post',
        contentType: 'application/json',
        payload: JSON.stringify(input),
        headers: {
          'OAI-Sites-Authorization': 'Bearer ' + gateway,
          'x-followthrough-scheduler-key': key,
        },
        followRedirects: false,
        muteHttpExceptions: true,
      },
    );
    let result;
    try {
      result = JSON.parse(response.getContentText());
    } catch (_) {
      throw new Error('Followthrough returned an unexpected response.');
    }
    if (response.getResponseCode() !== 200 || result.ok !== true)
      return actionResponse_(
        parameters,
        'Could not update task',
        result.error || 'Open the latest calendar event and try again.',
        true,
        result,
      );
    return actionResponse_(
      parameters,
      'Done',
      result.message || 'Followthrough updated the task.',
      false,
      result,
    );
  } catch (error) {
    const message =
      error.message || 'Try again from the latest calendar event.';
    return actionResponse_(parameters, 'Could not update task', message, true, {
      ok: false,
      error: message,
    });
  }
}

function relayEmailWebhook_(event) {
  const properties = PropertiesService.getScriptProperties();
  const expected = properties.getProperty('EMAIL_WEBHOOK_KEY') || '';
  const supplied = String(event.parameter.email_key || '');
  if (!expected || supplied !== expected)
    throw new Error('Email webhook authentication failed.');

  const gateway = properties.getProperty('SITES_GATEWAY_TOKEN');
  const key = properties.getProperty('SCHEDULER_KEY');
  const payload = event.postData && event.postData.contents;
  if (!gateway || !key || !payload)
    throw new Error('Followthrough email relay is not configured.');

  const response = UrlFetchApp.fetch(
    'https://followthrough.link/api/email/capture',
    {
      method: 'post',
      contentType: 'application/json',
      payload: payload,
      headers: {
        'OAI-Sites-Authorization': 'Bearer ' + gateway,
        'x-followthrough-scheduler-key': key,
        'x-followthrough-email-relay': '1',
      },
      followRedirects: false,
      muteHttpExceptions: true,
    },
  );
  const status = response.getResponseCode();
  if (status < 200 || status >= 300)
    throw new Error(
      'Followthrough email capture returned HTTP ' + status + '.',
    );
  let result;
  try {
    result = JSON.parse(response.getContentText());
  } catch (_) {
    throw new Error('Followthrough returned an unexpected email response.');
  }
  if (result.ok !== true)
    throw new Error(
      result.error || 'Followthrough could not capture the email.',
    );
  return ContentService.createTextOutput(JSON.stringify(result)).setMimeType(
    ContentService.MimeType.JSON,
  );
}

function actionResponse_(parameters, title, message, isError, result) {
  if (parameters && parameters.relay === '1')
    return ContentService.createTextOutput(JSON.stringify(result)).setMimeType(
      ContentService.MimeType.JSON,
    );
  return actionPage_(title, message, isError);
}

function calendarActionInput_(parameters) {
  if (!parameters) return null;
  const compact = String(parameters.k || '');
  if (compact)
    return /^[A-Za-z0-9_-]{65,110}$/.test(compact) ? { k: compact } : null;
  const action = String(parameters.action || '');
  const input = {
    task: String(parameters.task || ''),
    action: action,
    stamp: String(parameters.stamp || ''),
    signature: String(parameters.signature || ''),
  };
  if (
    !/^(complete|add_more_time|postpone|push_next_week|delete|priority_(low|medium|high|top))$/.test(action) ||
    !/^[A-Za-z0-9_-]{1,100}$/.test(input.task) ||
    !/^[0-9TZ:._+-]{10,40}$/.test(input.stamp) ||
    !/^[a-f0-9]{64}$/.test(input.signature)
  )
    return null;
  return input;
}

// Keep the logo inline so signed task links never make an image request.
function actionMark_() {
  return (
    '<svg aria-hidden="true" width="44" height="44" viewBox="24 20 150 150" fill="#35EAB1">' +
    '<path d="M33 95C45 54.84 114 79.155 170 37C165 73.215 140 85.215 97.53 88.425L88.53 111.05Q128 108.365 148 94C143 126 121.1 136.3 77.199 137.402Q61.423 167.035 28 168L62.26 92Z"/>' +
    '<circle cx="88" cy="37.5" r="15.75"/>' +
    '</svg>'
  );
}

function actionPage_(title, message, isError) {
  return HtmlService.createHtmlOutput(
    '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>Followthrough</title></head><body><main>' +
      (isError ? '<div class="error">!</div>' : actionMark_()) +
      '<h1>' +
      escapeHtml_(title) +
      '</h1>' +
      '<p>' +
      escapeHtml_(message) +
      '</p><p>You can close this page.</p></main>' +
      actionStyle_() +
      '</body></html>',
  ).setTitle('Followthrough');
}

function actionStyle_() {
  return (
    '<style>html{color-scheme:light}body{margin:0;background:#f7f9fc;color:#15243b;' +
    'font:16px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}main{box-sizing:border-box;' +
    'max-width:520px;margin:12vh auto;padding:32px;text-align:center;background:white;border:1px solid #dbe3ef;' +
    'border-radius:18px;box-shadow:0 18px 55px rgba(21,36,59,.1)}.error{font-size:38px}h1{font-size:28px;' +
    'margin:14px 0 10px}p{color:#60718a;line-height:1.55;margin:8px 0}</style>'
  );
}

function escapeHtml_(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}
