import { suspensionMessage } from "@/lib/queries";
import type { Suspension } from "@/lib/types";

/**
 * Shown on every page to someone whose account is suspended, so they know why the buttons don't
 * work. Calm and factual: what's paused, until when, and why (the admin's words).
 */
export function SuspendedNotice({ suspension }: { suspension: Suspension }) {
  return (
    <div role="status" className="border-b border-[#7A2E1C]/30 bg-[#F4E1DC]/40">
      <p className="mx-auto w-full max-w-[1100px] px-4 py-[10px] text-[13px] leading-snug text-[#7A2E1C] desk:px-6">
        {suspensionMessage(suspension)}
      </p>
    </div>
  );
}
