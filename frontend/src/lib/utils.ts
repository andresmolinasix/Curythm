import { clsx, type ClassValue } from "clsx";
import { twMerge } from "tailwind-merge";
import { BaseError } from "viem";

export function cn(...inputs: ClassValue[]) {
  return twMerge(clsx(inputs));
}

const PENDING =
  "MetaMask already has a request waiting. Click the MetaMask fox in your browser toolbar, approve or reject it, then try again.";

/** EIP-1193 / JSON-RPC error codes MetaMask returns, mapped to what the person should do. */
const CODE_MESSAGES: Record<number, string> = {
  [-32002]: PENDING,
  4001: "You rejected the request in MetaMask.",
  4100: "MetaMask is locked or this site isn't connected. Unlock MetaMask and try again.",
  4902: "Unichain Sepolia isn't added to MetaMask yet. Try again and approve adding the network.",
};

function codeOf(error: unknown): number | undefined {
  let current: unknown = error;
  // Wallet errors are often wrapped: look through `cause` for the first numeric code.
  for (let depth = 0; current && depth < 6; depth++) {
    const code = (current as { code?: unknown }).code;
    if (typeof code === "number") return code;
    current = (current as { cause?: unknown }).cause;
  }
  return undefined;
}

/** Short, human-readable message for wallet / contract errors. */
export function errorMessage(error: unknown): string {
  if (!error) return "";

  const code = codeOf(error);
  if (code !== undefined && CODE_MESSAGES[code]) return CODE_MESSAGES[code];

  if (error instanceof BaseError) {
    if (error.name === "UserRejectedRequestError" || /rejected|denied/i.test(error.shortMessage)) {
      return CODE_MESSAGES[4001];
    }
    if (error.name === "ProviderNotFoundError" || error.name === "ConnectorNotFoundError") {
      return "MetaMask isn't available in this browser. Install the MetaMask extension in Chrome, Brave, Firefox or Edge.";
    }
    if (/resource not available|already pending/i.test(error.message)) return PENDING;
    return error.shortMessage;
  }

  // Plain objects from the wallet ({ code, message }) and ordinary Errors.
  const message = (error as { message?: unknown }).message;
  if (typeof message === "string" && message) {
    if (/resource not available|already pending/i.test(message)) return PENDING;
    return message;
  }
  return "Something went wrong talking to MetaMask. Open MetaMask, check for a pending request, and try again.";
}
