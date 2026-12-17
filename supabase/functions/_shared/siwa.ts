import { BUNDLE_ID, signJWT } from "./apns.ts";

export const APPLE_ID = "https://appleid.apple.com";

export function signClientSecret(
  teamId: string,
  keyId: string,
  privateKey: string,
  iat: number,
) {
  return signJWT(keyId, privateKey, {
    iss: teamId,
    sub: BUNDLE_ID,
    aud: APPLE_ID,
    iat,
    exp: iat + 300,
  });
}
