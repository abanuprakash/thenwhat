"use client";
import { useActionState, useState } from "react";
import { adminSuspend, adminUnsuspend } from "@/app/dashboard-actions";
import type { FormState } from "@/lib/action-utils";
import { ConfirmButton, type Outcome } from "@/components/Confirm";
import { FormError } from "@/components/FormError";
import { guard, useKeepOnError } from "@/lib/client-action";

const LENGTHS = [
  { value: "1", label: "1 day" },
  { value: "7", label: "7 days" },
  { value: "30", label: "30 days" },
  { value: "forever", label: "Until I lift it" },
  { value: "date", label: "Until a date…" },
] as const;

function firstError(state: FormState): string | undefined {
  return state.error ?? Object.values(state.fieldErrors ?? {}).flat()[0];
}

/** Suspend someone: a reason they'll see, how long, and whether to hide their lines. Confirmed in a dialog. */
export function SuspendForm({ handle, visibleLines, minDate }: { handle: string; visibleLines: number; minDate: string }) {
  const [state, action] = useActionState<FormState, FormData>(guard(adminSuspend), {});
  const keep = useKeepOnError(state);
  const [length, setLength] = useState<string>("7");
  const err = firstError(state);

  const outcomes = (form: FormData): Outcome[] => {
    const hide = form.get("hideLines") === "on";
    const list: Outcome[] = [
      { tone: "minus", text: "They can still sign in and read, but can't write, edit, vote, follow, report, invite or change their profile." },
      { tone: "info", text: "They'll see a notice with your reason, and when it ends." },
    ];
    if (hide && visibleLines > 0) {
      list.push({ tone: "minus", text: `Their ${visibleLines} visible ${visibleLines === 1 ? "line is" : "lines are"} hidden from everyone.` });
    }
    list.push({ tone: "info", text: "Nothing is deleted. You can lift it any time, and bring hidden lines back." });
    return list;
  };

  return (
    <form action={action} {...keep} className="space-y-4">
      <input type="hidden" name="handle" value={handle} />
      <div>
        <label htmlFor="suspend-reason" className="eyebrow mb-1 block">
          Reason (they&apos;ll see this)
        </label>
        <input
          id="suspend-reason"
          name="reason"
          required
          minLength={3}
          maxLength={300}
          placeholder="e.g. Posting the same advert in every story"
          className="field"
          aria-describedby={state.fieldErrors?.reason ? "suspend-reason-error" : undefined}
        />
        {state.fieldErrors?.reason && (
          <p id="suspend-reason-error" className="mt-1 text-xs text-red-800">
            {state.fieldErrors.reason[0]}
          </p>
        )}
      </div>
      <div className="flex flex-wrap items-end gap-3">
        <div>
          <label htmlFor="suspend-length" className="eyebrow mb-1 block">
            How long
          </label>
          <select id="suspend-length" name="length" value={length} onChange={(e) => setLength(e.target.value)} className="field !w-auto">
            {LENGTHS.map((l) => (
              <option key={l.value} value={l.value}>
                {l.label}
              </option>
            ))}
          </select>
        </div>
        {length === "date" && (
          <div>
            <label htmlFor="suspend-until" className="eyebrow mb-1 block">
              Ends on
            </label>
            <input id="suspend-until" name="until" type="date" min={minDate} required className="field !w-auto" />
          </div>
        )}
      </div>
      {visibleLines > 0 && (
        <label className="flex items-start gap-2 text-sm text-muted">
          <input type="checkbox" name="hideLines" className="mt-[3px]" />
          <span>
            Also hide their {visibleLines} visible {visibleLines === 1 ? "line" : "lines"} (for spam). Lifting the suspension can bring them back.
          </span>
        </label>
      )}
      <ConfirmButton
        error={err}
        label={`Suspend @${handle}`}
        className="btn-secondary !border-[#7A2E1C]/40 !text-[#7A2E1C]"
        eyebrow="Account"
        title={`Suspend @${handle}?`}
        outcomes={outcomes}
        confirmLabel="Suspend"
        pendingLabel="Suspending"
        caution
      />
      {state.ok && (
        <p role="status" className="text-sm text-muted">
          {state.ok}
        </p>
      )}
      <FormError className="text-sm text-red-800">{err}</FormError>
    </form>
  );
}

/** Lift a suspension, optionally bringing back the lines it hid. */
export function UnsuspendForm({ handle, hiddenLines }: { handle: string; hiddenLines: number }) {
  const [state, action] = useActionState<FormState, FormData>(guard(adminUnsuspend), {});
  const err = firstError(state);
  return (
    <form action={action} className="space-y-3">
      <input type="hidden" name="handle" value={handle} />
      {hiddenLines > 0 && (
        <label className="flex items-start gap-2 text-sm text-muted">
          <input type="checkbox" name="restoreLines" defaultChecked className="mt-[3px]" />
          <span>
            Bring back the {hiddenLines} {hiddenLines === 1 ? "line" : "lines"} the suspension hid
          </span>
        </label>
      )}
      <ConfirmButton
        error={err}
        label="Lift suspension"
        className="btn-outline-gold"
        eyebrow="Account"
        title={`Lift @${handle}'s suspension?`}
        outcomes={(form) => [
          { tone: "plus", text: "They can write, vote, follow and report again, as their plan allows." },
          ...(form.get("restoreLines") === "on" && hiddenLines > 0
            ? [{ tone: "plus" as const, text: `Their ${hiddenLines} hidden ${hiddenLines === 1 ? "line comes" : "lines come"} back.` }]
            : []),
        ]}
        confirmLabel="Lift it"
        pendingLabel="Saving"
      />
      {state.ok && (
        <p role="status" className="text-sm text-muted">
          {state.ok}
        </p>
      )}
      <FormError className="text-sm text-red-800">{err}</FormError>
    </form>
  );
}
