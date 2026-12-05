// Tests de la logique pure : `deno test supabase/functions/delete-account/`.
import { assertEquals } from "jsr:@std/assert@1";
import { appleSubs, jwtSub, normalizePem, parseBody } from "./logic.ts";

Deno.test("parseBody : vide, sans code, avec code", () => {
  assertEquals(parseBody(""), {});
  assertEquals(parseBody("{}"), {});
  assertEquals(parseBody('{"appleAuthorizationCode":null}'), {});
  assertEquals(parseBody('{"appleAuthorizationCode":"c1a2.b-3_x"}'), {
    appleAuthorizationCode: "c1a2.b-3_x",
  });
});

Deno.test("parseBody : refus", () => {
  assertEquals(parseBody("{"), null);
  assertEquals(parseBody("[]"), null);
  assertEquals(parseBody("null"), null);
  assertEquals(parseBody('{"appleAuthorizationCode":42}'), null);
  assertEquals(parseBody('{"appleAuthorizationCode":""}'), null);
  assertEquals(parseBody('{"appleAuthorizationCode":"a b"}'), null);
  assertEquals(
    parseBody(`{"appleAuthorizationCode":"${"a".repeat(513)}"}`),
    null,
  );
});

Deno.test("appleSubs : identités Apple seulement", () => {
  assertEquals(appleSubs(undefined), new Set());
  assertEquals(appleSubs([{ provider: "anonymous", id: "x" }]), new Set());
  assertEquals(
    appleSubs([
      { provider: "apple", id: "id-1", identity_data: { sub: "sub-1" } },
      { provider: "apple", id: "id-2" },
      { provider: "google", id: "g", identity_data: { sub: "g" } },
      null,
      { provider: "apple", id: "" },
    ]),
    new Set(["sub-1", "id-2"]),
  );
});

function fakeJwt(payload: unknown): string {
  const b64 = btoa(JSON.stringify(payload))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  return `e30.${b64}.sig`;
}

Deno.test("jwtSub", () => {
  assertEquals(jwtSub(fakeJwt({ sub: "001234.abc.0987", aud: "x" })), "001234.abc.0987");
  assertEquals(jwtSub(fakeJwt({ aud: "x" })), null);
  assertEquals(jwtSub("pas-un-jwt"), null);
  assertEquals(jwtSub("a.!!!.c"), null);
  assertEquals(jwtSub(undefined), null);
});

Deno.test("normalizePem : retours à la ligne échappés", () => {
  assertEquals(normalizePem("-----BEGIN-----\\nABC\\n-----END-----\n"), "-----BEGIN-----\nABC\n-----END-----");
});
