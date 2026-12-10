/**
 * Maps server/network error codes to plain-language messages.
 * Preserves a short Details code when available; only uses "Network error" on actual fetch failures.
 */
export interface FormattedError {
  message: string;
  detail?: string;
}

export class RpcRequestError extends Error {
  readonly code?: string;
  readonly isNetworkFailure: boolean;

  constructor(message: string, opts?: { code?: string; isNetworkFailure?: boolean }) {
    super(message);
    this.name = 'RpcRequestError';
    this.code = opts?.code;
    this.isNetworkFailure = Boolean(opts?.isNetworkFailure);
  }
}

export function isLikelyNetworkFailure(err: unknown): boolean {
  if (err instanceof RpcRequestError) return err.isNetworkFailure;
  if (err instanceof TypeError) return true;
  const msg = err instanceof Error ? err.message.toLowerCase() : '';
  return (
    msg.includes('failed to fetch') ||
    msg.includes('networkerror') ||
    msg.includes('network request failed') ||
    msg.includes('load failed') ||
    msg.includes('err_internet_disconnected')
  );
}

export function formatRpcException(err: unknown, fallback = 'Request failed'): FormattedError {
  if (err instanceof RpcRequestError) {
    if (err.isNetworkFailure) {
      return {
        message: 'Connection issue. Check your Wi-Fi and try again.',
        detail: err.code || 'NETWORK_ERROR',
      };
    }
    const schemaOutdated =
      err.message.includes('schema cache') || err.code === 'PGRST202';
    if (schemaOutdated) {
      return {
        message: 'Database is out of date. Run supabase/consolidated/run_all.sql',
        detail: err.code || 'PGRST202',
      };
    }
    return {
      message: err.message || fallback,
      detail: err.code,
    };
  }
  if (isLikelyNetworkFailure(err)) {
    return {
      message: 'Connection issue. Check your Wi-Fi and try again.',
      detail: 'NETWORK_ERROR',
    };
  }
  const msg = err instanceof Error ? err.message : fallback;
  return { message: msg || fallback };
}

export function formatTeamError(code?: string, isNetworkFailure = false): FormattedError {
  if (isNetworkFailure || !code) {
    return {
      message: 'Connection issue. Check your Wi-Fi and try again.',
      detail: code || 'NETWORK_ERROR',
    };
  }
  switch (code) {
    case 'INVALID_CODE':
      return { message: 'That team code was not recognized. Check your card and try again.', detail: code };
    case 'ACTIVE_ELSEWHERE':
      return { message: 'Your team is open on another device. Take over?', detail: code };
    case 'TAKEOVER_LIMIT_REACHED':
      return {
        message: 'Too many device switches. Ask a volunteer at the desk to release your session.',
        detail: code,
      };
    case 'SESSION_REPLACED':
      return { message: 'Your team is now playing on another device.', detail: code };
    case 'TOO_MANY_ATTEMPTS':
      return { message: 'Too many failed attempts. Wait a minute and try again.', detail: code };
    case 'RATE_LIMITED':
      return { message: 'Too many taps at once. Wait a second and try again.', detail: code };
    case 'ALREADY_LOCKED':
      return { message: 'Your answer is already locked in for this scenario.', detail: code };
    case 'QUESTION_NOT_OPEN':
    case 'QUESTION_CLOSED':
      return { message: 'This scenario has already closed.', detail: code };
    case 'IN_TRANSITION':
      return { message: 'Next scenario is preparing. Wait one second and lock again.', detail: code };
    case 'PAUSED':
      return { message: 'The quiz is paused by the host. Stand by.', detail: code };
    case 'ROUND_ENDED':
    case 'ROUND_NOT_ACTIVE':
      return { message: 'The round is not active right now.', detail: code };
    case 'PRACTICE_NOT_ACTIVE':
      return { message: 'Practice drill is not currently open.', detail: code };
    case 'TIEBREAK_NOT_ACTIVE':
    case 'NOT_IN_TIEBREAK':
      return { message: 'No active tiebreaker for your unit.', detail: code };
    case 'KEY_MISSING':
    case 'QUESTION_NOT_FOUND':
      return { message: 'Scenario key is not loaded. Alert a volunteer immediately.', detail: code };
    case 'NOT_STARTED':
      return { message: 'Tap BEGIN MISSION to start your scenarios.', detail: code };
    case 'TIME_EXPIRED':
      return { message: 'Time expired before your lock reached the server.', detail: code };
    case 'INVALID_OPTION':
      return { message: 'Select one of the four options before locking.', detail: code };
    default:
      return { message: 'Unable to complete that request.', detail: code };
  }
}

export function mapTeamError(code?: string): string {
  const f = formatTeamError(code, !code);
  return f.detail && f.detail !== 'NETWORK_ERROR' ? `${f.message} (Details: ${f.detail})` : f.message;
}
