/** The six digits after the # of /code, or nothing. The sign-in email links here (functions/src/otp.ts). */
export const codeFrom = (hash: string) => /^#(\d{6})$/.exec(hash)?.[1];
