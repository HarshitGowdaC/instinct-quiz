// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { ConfirmDialog } from './Modal';

afterEach(() => {
  cleanup();
});

describe('ConfirmDialog', () => {
  it('enables confirm when typing lowercase with spaces and submits on Enter', async () => {
    const onConfirm = vi.fn().mockResolvedValue(undefined);
    const onCancel = vi.fn();

    render(
      <ConfirmDialog
        open
        title="RESET EVENT DATA"
        message="Type RESET to confirm."
        confirmLabel="RESET EVENT"
        requireText="RESET"
        danger
        onConfirm={onConfirm}
        onCancel={onCancel}
      />
    );

    const input = screen.getByPlaceholderText('RESET') as HTMLInputElement;
    const btn = screen.getByRole('button', { name: 'RESET EVENT' }) as HTMLButtonElement;

    expect(btn.disabled).toBe(true);

    fireEvent.change(input, { target: { value: '  reset  ' } });
    expect(btn.disabled).toBe(false);

    fireEvent.keyDown(input, { key: 'Enter' });
    await waitFor(() => expect(onConfirm).toHaveBeenCalledTimes(1));
  });

  it('supports END confirmation word and Escape cancel', () => {
    const onConfirm = vi.fn();
    const onCancel = vi.fn();

    render(
      <ConfirmDialog
        open
        title="END QUESTION NOW?"
        message="Type END to confirm."
        requireText="END"
        danger
        onConfirm={onConfirm}
        onCancel={onCancel}
      />
    );

    const input = screen.getByPlaceholderText('END');
    const btn = screen.getByRole('button', { name: 'CONFIRM' }) as HTMLButtonElement;

    fireEvent.change(input, { target: { value: ' end ' } });
    expect(btn.disabled).toBe(false);

    fireEvent.keyDown(window, { key: 'Escape' });
    expect(onCancel).toHaveBeenCalledTimes(1);
  });

  it('keeps dialog open and shows error message when onConfirm rejects', async () => {
    const onConfirm = vi.fn().mockRejectedValue(new Error('Not signed in as admin.'));
    const onCancel = vi.fn();

    render(
      <ConfirmDialog
        open
        title="RESET EVENT DATA"
        message="Type RESET to confirm."
        confirmLabel="RESET EVENT"
        requireText="RESET"
        danger
        onConfirm={onConfirm}
        onCancel={onCancel}
      />
    );

    const input = screen.getByPlaceholderText('RESET');
    const btn = screen.getByRole('button', { name: 'RESET EVENT' });

    fireEvent.change(input, { target: { value: 'reset' } });
    fireEvent.click(btn);

    await waitFor(() => {
      expect(screen.getByRole('alert').textContent).toBe('Not signed in as admin.');
    });
    expect(screen.getByRole('dialog')).toBeTruthy();
  });
});
