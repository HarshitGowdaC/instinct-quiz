interface TakenOverScreenProps {
  onTakeOverAgain: () => void;
}

export function TakenOverScreen({ onTakeOverAgain }: TakenOverScreenProps) {
  return (
    <div className="border-4 border-black bg-white p-6 space-y-4 text-center">
      <p className="text-xs font-bold uppercase tracking-widest">SESSION TERMINATED</p>
      <h1 className="font-display text-3xl uppercase">
        This team is now playing on another device.
      </h1>
      <p className="text-sm">
        Only one device can play per team code at a time. If this was a mistake, you can take
        over again.
      </p>
      <button
        type="button"
        onClick={onTakeOverAgain}
        className="w-full py-4 bg-black text-white font-display text-2xl uppercase tracking-wider border-2 border-black"
      >
        TAKE OVER AGAIN
      </button>
    </div>
  );
}
