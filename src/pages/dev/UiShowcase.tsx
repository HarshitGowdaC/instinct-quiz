import { useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
import {
  Badge,
  Button,
  Modal,
  OptionCard,
  Panel,
  Stat,
  Table,
  Timer,
  Toast,
} from '../../components/ui';

export default function UiShowcase() {
  const [selected, setSelected] = useState<'A' | 'B'>('A');
  const [modalOpen, setModalOpen] = useState(false);
  const endsAt = new Date(Date.now() + 28000).toISOString();

  return (
    <EmergencyShell wide>
      <div className="space-y-6">
        <Panel label="DEV UI SHOWCASE // ALL TOKENS & COMPONENTS">
          <div className="flex flex-wrap gap-2">
            <Badge tone="neutral">NEUTRAL</Badge>
            <Badge tone="amber">AMBER</Badge>
            <Badge tone="green">SAFE / LOCKED</Badge>
            <Badge tone="red">DANGER / ELIMINATED</Badge>
          </div>
          <div className="mt-4 flex flex-wrap gap-3">
            <Button variant="primary">PRIMARY AMBER</Button>
            <Button variant="secondary">SECONDARY</Button>
            <Button variant="safe">SAFE GREEN</Button>
            <Button variant="danger" onClick={() => setModalOpen(true)}>
              OPEN DANGER MODAL
            </Button>
          </div>
        </Panel>

        <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
          <Panel label="TIMER & STATS">
            <div className="space-y-4">
              <Timer endsAt={endsAt} durationS={60} showHintAt10s />
              <div className="grid grid-cols-3 gap-4 border-t border-[var(--border-hairline)] pt-4">
                <Stat label="ONLINE" value="42/46" accent="amber" />
                <Stat label="LOCKED" value="39" accent="green" />
                <Stat label="ELIMINATED" value="10" accent="red" />
              </div>
            </div>
          </Panel>

          <Panel label="OPTION CARDS & TOASTS">
            <div className="space-y-2.5">
              <OptionCard
                letter="A"
                text="Selected option with amber border and glow"
                selected={selected === 'A'}
                locked={false}
                dimmed={false}
                disabled={false}
                onSelect={() => setSelected('A')}
              />
              <OptionCard
                letter="B"
                text="Locked option with green stamp"
                selected={false}
                locked
                dimmed={false}
                disabled
                onSelect={() => undefined}
              />
              <Toast tone="green" message="Answer recorded. Wait for the next question." />
              <Toast tone="red" message="Your team is open on another device. Take over?" />
            </div>
          </Panel>
        </div>

        <Panel label="STICKY TABLE">
          <Table headers={['RANK', 'TEAM', 'POINTS', 'TIME']}>
            <tr>
              <td className="px-3 py-2 text-[var(--accent-amber)] font-bold">#1</td>
              <td className="px-3 py-2 font-bold">Alpha Squad</td>
              <td className="px-3 py-2 tabular-nums">120</td>
              <td className="px-3 py-2 tabular-nums">145.2s</td>
            </tr>
            <tr>
              <td className="px-3 py-2 text-[var(--accent-amber)] font-bold">#2</td>
              <td className="px-3 py-2 font-bold">Bravo Unit</td>
              <td className="px-3 py-2 tabular-nums">110</td>
              <td className="px-3 py-2 tabular-nums">160.8s</td>
            </tr>
          </Table>
        </Panel>

        <Modal
          open={modalOpen}
          title="CONFIRM RESET"
          message="Type RESET to confirm."
          requireText="RESET"
          danger
          onCancel={() => setModalOpen(false)}
          onConfirm={() => setModalOpen(false)}
        />
      </div>
    </EmergencyShell>
  );
}
