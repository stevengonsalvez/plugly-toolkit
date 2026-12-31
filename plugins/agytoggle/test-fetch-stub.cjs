// Preloaded into the agytoggle child process by the tests (node --require), so no test reaches Google.
// CommonJS because --require works on every Node the plugin supports (--import needs 18.18).
// Token endpoint answers 400 invalid_grant, userinfo answers 401, any other URL is refused loudly.
globalThis.fetch = async (input) => {
  const url = typeof input === 'string' ? input : input.url;
  if (url === 'https://oauth2.googleapis.com/token') {
    return new Response(JSON.stringify({ error: 'invalid_grant', stubbed: true }), { status: 400 });
  }
  if (url.startsWith('https://www.googleapis.com/oauth2/v3/userinfo')) {
    return new Response('{}', { status: 401 });
  }
  throw new Error(`test-fetch-stub: unexpected network call to ${url}`);
};
