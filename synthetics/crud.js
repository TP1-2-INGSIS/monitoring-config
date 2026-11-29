/*
 * Synthetics SCRIPT_API (Node API runtime) - flujo CRUD de Snippet Searcher (${environment}).
 *
 * Renderizado por Terraform con templatefile(): las unicas secuencias de
 * interpolacion permitidas en este archivo son las variables del template
 * (base_url, auth0_domain, auth0_audience, environment, client_id_key,
 * client_secret_key). NO usar template literals de JS: se escriben con "+".
 *
 * Flujo:
 *   1. POST https://<auth0_domain>/oauth/token (client_credentials) -> access_token
 *   2. POST   <base_url>/api/snippets      -> 201 y body con id
 *   3. GET    <base_url>/api/snippets/{id} -> 200 y el mismo id/nombre
 *   4. DELETE <base_url>/api/snippets/{id} -> 204
 * Si el paso 3 falla igual se intenta el DELETE para no dejar basura.
 *
 * Cada fallo termina el check con un mensaje claro (assert con mensaje).
 */
const assert = require("assert");

const BASE_URL = "${base_url}";
const AUTH0_DOMAIN = "${auth0_domain}";
const AUDIENCE = "${auth0_audience}";
const CLIENT_ID = $secure.${client_id_key};
const CLIENT_SECRET = $secure.${client_secret_key};

const TIMEOUT = { request: 30000 };

// Envuelve $http (callback) en una promesa. Un error de red falla el check.
function call(method, options, step) {
  return new Promise(function (resolve) {
    $http[method](options, function (error, response, body) {
      assert.ok(!error, step + ": error de red: " + (error && error.message));
      console.log(step + ": HTTP " + response.statusCode);
      resolve({ response: response, body: body });
    });
  });
}

function parseJson(body, step) {
  try {
    return typeof body === "string" ? JSON.parse(body) : body;
  } catch (e) {
    assert.fail(step + ": la respuesta no es JSON valido: " + String(body).substring(0, 200));
  }
}

async function main() {
  // 1. Token (machine-to-machine). El 'sub' del token es <client_id>@clients.
  const tokenRes = await call(
    "post",
    {
      url: "https://" + AUTH0_DOMAIN + "/oauth/token",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        client_id: CLIENT_ID,
        client_secret: CLIENT_SECRET,
        audience: AUDIENCE,
        grant_type: "client_credentials",
      }),
      timeout: TIMEOUT,
    },
    "auth0 token"
  );
  assert.strictEqual(
    tokenRes.response.statusCode,
    200,
    "auth0 token: se esperaba 200 y vino " + tokenRes.response.statusCode +
      " (revisar client id/secret, que la app M2M este autorizada sobre la API y el audience)"
  );
  const token = parseJson(tokenRes.body, "auth0 token").access_token;
  assert.ok(token, "auth0 token: la respuesta no trae access_token");

  const headers = {
    Authorization: "Bearer " + token,
    "Content-Type": "application/json",
  };
  const name = "synthetic-${environment}-" + Date.now();

  // 2. Crear. description es obligatoria; language/version/content se validan contra Language.
  const created = await call(
    "post",
    {
      url: BASE_URL + "/api/snippets",
      headers: headers,
      body: JSON.stringify({
        name: name,
        description: "Snippet creado por el monitor de Synthetics (se borra al final)",
        language: "printscript",
        version: "1.1",
        content: "println(1);",
      }),
      timeout: TIMEOUT,
    },
    "crear snippet"
  );
  assert.strictEqual(
    created.response.statusCode,
    201,
    "crear snippet: se esperaba 201 y vino " + created.response.statusCode + " - " + String(created.body).substring(0, 300)
  );
  const id = parseJson(created.body, "crear snippet").id;
  assert.ok(id, "crear snippet: la respuesta no trae id");

  let readError = null;
  try {
    // 3. Leer
    const read = await call("get", { url: BASE_URL + "/api/snippets/" + id, headers: headers, timeout: TIMEOUT }, "leer snippet");
    assert.strictEqual(read.response.statusCode, 200, "leer snippet: se esperaba 200 y vino " + read.response.statusCode);
    const detail = parseJson(read.body, "leer snippet");
    assert.strictEqual(detail.id, id, "leer snippet: el id devuelto no coincide con el creado");
    assert.strictEqual(detail.name, name, "leer snippet: el nombre devuelto no coincide con el creado");
  } catch (e) {
    readError = e;
  }

  // 4. Borrar (siempre, aunque la lectura haya fallado)
  const deleted = await call("delete", { url: BASE_URL + "/api/snippets/" + id, headers: headers, timeout: TIMEOUT }, "borrar snippet");
  if (readError) {
    throw readError;
  }
  assert.strictEqual(deleted.response.statusCode, 204, "borrar snippet: se esperaba 204 y vino " + deleted.response.statusCode);
  console.log("CRUD OK (" + id + ")");
}

main().catch(function (err) {
  console.error("CRUD FALLO: " + err.message);
  // Reabre el error fuera de la promesa para que Synthetics marque el check como FAILED.
  setTimeout(function () {
    throw err;
  }, 0);
});
