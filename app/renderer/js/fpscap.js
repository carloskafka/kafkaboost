'use strict';
// Frame caps page: the steps to set NVIDIA's per-program Max Frame Rate by hand. The number only fills in the step text: it is not
// saved, and nothing on the PC is read or changed.
(function () {
  const { $, t } = KB;
  const SUGGESTED_CAP = 146;

  const capFrom = (text) => (/^[1-9]\d*$/.test(text) ? text : SUGGESTED_CAP);
  const render = () => KB.setText($('fpsNvStepCap'), t('fpscap.nvidia.step3', { fps: capFrom($('fpsNvCap').value) }));

  KB.registerView('fpscap', { onShow: render });
  document.addEventListener('DOMContentLoaded', () => {
    $('fpsNvCap').addEventListener('input', render);
    KB.onSettingsChanged(render);
  });
})();
