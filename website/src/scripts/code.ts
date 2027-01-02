/** "Copy code" in the sign-in email leads to /code#123456, because mail apps allow no scripts.
 *  Browsers never send what follows the # to a server, so the code stays on the phone. */
import { codeFrom } from '../lib/code';

const digits = document.getElementById('digits')!;
const status = document.getElementById('copied')!;
const copy = document.getElementById('copy') as HTMLButtonElement;

function show() {
  const code = codeFrom(location.hash);
  document.getElementById('have')!.hidden = !code;
  document.getElementById('none')!.hidden = !!code;
  digits.textContent = code ?? '';
  status.textContent = '';
}

copy.addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText(digits.textContent!);
    status.textContent = 'Copied. Go back to the Rakta Bandhan app and paste it.';
  } catch {
    getSelection()!.selectAllChildren(digits);
    status.textContent = 'The code is selected. Copy it from here.';
  }
});
addEventListener('hashchange', show);
show();
