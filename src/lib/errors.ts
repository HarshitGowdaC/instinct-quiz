/**
 * Maps raw server/network error codes to plain, user-friendly messages.
 * Never expose raw internal error codes to teams.
 */
export function mapTeamError(code?: string): string {
  switch (code) {
    case 'INVALID_CODE':
      return 'That team code was not recognized. Check your card and try again.';
    case 'ACTIVE_ELSEWHERE':
      return 'Your team is open on another device. Take over?';
    case 'SESSION_REPLACED':
      return 'Your team is now playing on another device.';
    case 'TOO_MANY_ATTEMPTS':
      return 'Too many failed attempts. Wait a minute and try again.';
    case 'ALREADY_LOCKED':
      return 'Your answer is already locked in for this scenario.';
    case 'QUESTION_NOT_OPEN':
    case 'QUESTION_CLOSED':
      return 'This scenario has already closed.';
    case 'TIME_EXPIRED':
      return 'Time expired before your lock reached the server.';
    case 'INVALID_OPTION':
      return 'Select one of the four options before locking.';
    default:
      return 'Connection issue. Check your Wi-Fi and try again.';
  }
}
