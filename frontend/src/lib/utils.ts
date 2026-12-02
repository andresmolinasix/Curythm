import { clsx, type ClassValue } from "clsx";
import { twMerge } from "tailwind-merge";
import { BaseError } from "viem";

export function cn(...inputs: ClassValue[]) {
  return twMerge(clsx(inputs));
}

/** Short, human-readable message for wallet / contract errors. */
export function errorMessage(error: unknown): string {
  if (!error) return "";
  if (error instanceof BaseError) {
    if (error.name === "UserRejectedRequestError" || /rejected|denied/i.test(error.shortMessage)) {
      return "You rejected the request in your wallet.";
    }
    return error.shortMessage;
  }
  if (error instanceof Error) return error.message;
  return String(error);
}
