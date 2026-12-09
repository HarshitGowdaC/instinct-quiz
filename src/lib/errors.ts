/**
 * Maps server/network error codes to plain-language messages.
 * Preserves a short Details code when available; only uses "Network error" on actual fetch failures.
 */
export interface FormattedError {
  message: string;
  detail?: string;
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
    case 'PAUSED':
      return { message: 'The quiz is paused by the host. Stand by.', detail: code };
    case 'ROUND_ENDED':
    case 'ROUND_NOT_ACTIVE':
      return { message: 'The round is not active right now.', detail: code };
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
  return formatTeamError(code, !code).message;
}
