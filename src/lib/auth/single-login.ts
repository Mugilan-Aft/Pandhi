/** Single shared login credentials and session cookie for Pandhi. */
export const SINGLE_LOGIN_COOKIE = "pandhi_session";
export const SINGLE_LOGIN_EMAIL = "pandhi123@gmail.com";
export const SINGLE_LOGIN_PASSWORD = "Pandhi@123";

export const SINGLE_LOGIN_USER_ID = "931e5b7f-fd69-4162-a19e-06a44143d082";
export const SINGLE_LOGIN_RESTAURANT_ID =
  "00000000-0000-0000-0000-000000000001";

export function isValidSingleLogin(email: string, password: string): boolean {
  return (
    email.trim().toLowerCase() === SINGLE_LOGIN_EMAIL &&
    password === SINGLE_LOGIN_PASSWORD
  );
}
