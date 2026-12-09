import { Component, type ErrorInfo, type ReactNode } from 'react';
import { rpc } from '../lib/rpc';

interface ErrorBoundaryProps {
  children: ReactNode;
}

interface ErrorBoundaryState {
  hasError: boolean;
}

export class ErrorBoundary extends Component<ErrorBoundaryProps, ErrorBoundaryState> {
  state: ErrorBoundaryState = { hasError: false };

  static getDerivedStateFromError(): ErrorBoundaryState {
    return { hasError: true };
  }

  componentDidCatch(error: Error, info: ErrorInfo): void {
    console.error('Route render error:', error.message, info.componentStack);
    const route = typeof window !== 'undefined' ? window.location.pathname : '/';
    void rpc.reportClientError(route, error.message, info.componentStack?.slice(0, 400)).catch(() => undefined);
  }

  render() {
    if (this.state.hasError) {
      return (
        <div className="min-h-dvh flex items-center justify-center p-4 bg-[#0B0D0F] text-[#E8ECEF]">
          <div className="w-full max-w-md border border-[#2A3138] bg-[#14181C] p-6 space-y-4">
            <p className="text-xs font-mono uppercase tracking-widest text-[#FFB000]">
              SYSTEM RECOVERY
            </p>
            <h1 className="text-2xl font-bold uppercase">Something went wrong. Refresh the page.</h1>
            <p className="text-sm text-[#8B96A0]">
              Your team session is preserved. Reloading will restore your current screen.
            </p>
            <button
              type="button"
              onClick={() => window.location.reload()}
              className="w-full py-3 px-4 bg-[#FFB000] text-[#0B0D0F] font-mono text-sm font-bold uppercase tracking-wider"
            >
              Reload
            </button>
          </div>
        </div>
      );
    }

    return this.props.children;
  }
}
