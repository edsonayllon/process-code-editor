// Questions asked inside the window instead of with browser or system dialogs, which would block
// the webview. `ask` resolves to the label of the button chosen, or undefined on Escape.

export interface Question {
  title: string;
  message?: string;
  buttons: string[];
  /** The button that destroys something, shown in red. */
  destructive?: string;
  /** A text field, and what it starts with; its value comes back in `answer.text`. */
  field?: { placeholder?: string; value: string };
  resolve: (answer: { button?: string; text?: string }) => void;
}

export const questions = $state<{ current: Question | null }>({ current: null });

export function ask(title: string, message: string | undefined, buttons: string[], destructive?: string): Promise<string | undefined> {
  return new Promise((resolve) => {
    questions.current = { title, message, buttons, destructive, resolve: (a) => resolve(a.button) };
  });
}

export function prompt(title: string, message: string | undefined, value: string, buttons: string[], placeholder?: string): Promise<{ button?: string; text?: string }> {
  return new Promise((resolve) => {
    questions.current = { title, message, buttons, field: { value, placeholder }, resolve };
  });
}

export function tell(title: string, message?: string): Promise<string | undefined> {
  return ask(title, message, ["OK"]);
}
