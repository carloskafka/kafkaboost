'use strict';
// Help: three shortcuts to the pages people need when something went wrong, and a filter over the questions.
(function () {
  const { $ } = KB;
  const plain = (s) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();   // "configuracao" finds "configuração"

  function filter() {
    const needle = plain($('helpSearch').value.trim());
    let shown = 0;
    document.querySelectorAll('#help .faq details').forEach((d) => { d.hidden = !!needle && !plain(d.textContent).includes(needle); if (!d.hidden) shown++; });
    $('helpNone').hidden = shown > 0;
  }

  KB.registerView('help', { onShow() { filter(); } });
  document.addEventListener('DOMContentLoaded', () => {
    $('helpSearch').addEventListener('input', filter);
    document.querySelectorAll('#help [data-go]').forEach((b) => b.addEventListener('click', () => KB.showView(b.dataset.go)));
  });
  KB.onSettingsChanged(filter);
})();
