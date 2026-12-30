"use strict";

// AmneziaWG has its own UDP runtime. Do not mix its peers with 3x-ui clients.
const awgPrepareChoices = window.prepareChoices;
window.prepareChoices = function(profile) {
  awgPrepareChoices(profile);
  if (state?.hosting?.mode !== 'vps' || !state.persistent) return;
  const label = document.createElement('label');
  label.className = 'choice' + (profile === 'amneziawg' ? ' selected' : '');
  label.innerHTML = '<input type="checkbox" name="profiles" value="amneziawg" ' + (profile === 'amneziawg' ? 'checked' : '') + '><span class="choice-icon">' + svg('shield') + '</span><span><b dir="ltr">AmneziaWG · UDP</b><small>پورت ۵۸۵ · سرویس جدا روی VPS · فعلاً بدون سقف حجم و تاریخ انقضا</small></span><i></i>';
  $('#connection-choices').append(label);
  if (profile === 'amneziawg') {
    const form = $('#create-form');
    form.elements.count.value = 1;
    form.elements.quotaGB.value = 0;
    form.elements.days.value = 0;
  }
};

$('#connection-choices').addEventListener('change', event => {
  if (!event.target.matches('input[name="profiles"]')) return;
  const awg = $('#connection-choices input[value="amneziawg"]');
  if (!awg) return;
  if (event.target === awg && awg.checked) {
    $$('input[name="profiles"]', $('#connection-choices')).filter(input => input !== awg).forEach(input => {
      input.checked = false;
      input.closest('.choice')?.classList.remove('selected');
    });
    const form = $('#create-form');
    form.elements.count.value = 1;
    form.elements.quotaGB.value = 0;
    form.elements.days.value = 0;
    toast('AmneziaWG فعلاً برای یک نفر و بدون سقف حجم یا تاریخ انقضا ساخته می‌شود.');
  } else if (event.target !== awg && event.target.checked) {
    awg.checked = false;
    awg.closest('.choice')?.classList.remove('selected');
  }
});

window.appendAWGProfile = function(s, filter) {
  if(filter === 'cloud') return;
  const usable = s.hosting?.mode === 'vps' && !!s.persistent;
  const card = document.createElement('article');
  card.className = 'panel profile-card' + (usable ? '' : ' locked-profile');
  card.innerHTML = '<div class="profile-top"><span class="profile-icon">' + svg('shield') + '</span><span class="mini-label">VPS / UDP</span></div><h2 dir="ltr">AmneziaWG</h2><p>پروتکل مستقل با فایل .conf برای برنامهٔ AmneziaWG. برای اتصال، سرویس جدا و پورت UDP 585 باید روی AWS فعال باشند.</p><div class="profile-specs"><div><span>وضعیت</span><b>' + (usable ? 'قابل ساخت پس از راه‌اندازی سرویس' : 'نیازمند VPS با فضای دائمی') + '</b></div></div><button class="button secondary wide" data-create-profile="amneziawg" ' + (usable ? '' : 'disabled') + '>ساخت کانفیگ AmneziaWG</button>';
  $('#profiles-grid').append(card);
};

const awgSection = document.createElement('section');
awgSection.className = 'panel';
awgSection.innerHTML = '<h2>کانفیگ‌های AmneziaWG</h2><p id="awg-status" class="field-note">در حال بررسی سرویس UDP…</p><div id="awg-peers"></div><p class="field-note">این سرویس مستقل از Xray است. در این نسخه حجم و تاریخ انقضا برای AmneziaWG اعمال نمی‌شود؛ فایل خصوصی را فقط به صاحب اتصال بده.</p>';
$('#view-users').append(awgSection);

async function loadAWGPeers() {
  const status = $('#awg-status');
  try {
    const data = await api('/api/awg');
    status.textContent = data.ready ? 'سرویس AmneziaWG روی سرور آماده است · UDP 585' : 'سرویس AmneziaWG هنوز اجرا نشده؛ راهنمای نصب را ببین.';
    $('#awg-peers').innerHTML = data.peers.map(p => '<div class="activity-item"><div><b>' + esc(p.name) + '</b><small dir="ltr">' + esc(p.address) + '</small></div><a class="button secondary" href="/api/awg/peers/' + encodeURIComponent(p.id) + '">فایل .conf</a><button type="button" class="button secondary" data-awg-delete="' + esc(p.id) + '">لغو دسترسی</button></div>').join('') || '<p class="field-note">هنوز کاربری برای AmneziaWG ساخته نشده است.</p>';
  } catch(e) { status.textContent = e.message; }
}
window.renderAWG = function(s) {
  awgSection.hidden = s.hosting?.mode !== 'vps';
  if (!awgSection.hidden) loadAWGPeers();
};

$('#create-form').addEventListener('submit', async event => {
  const f = event.currentTarget;
  if (!f.querySelector('input[value="amneziawg"]:checked')) return;
  event.preventDefault();
  event.stopImmediatePropagation();
  $('#create-error').textContent = '';
  if (f.querySelectorAll('input[name="profiles"]:checked').length !== 1 || Number(f.elements.count.value) !== 1 || Number(f.elements.quotaGB.value) !== 0 || Number(f.elements.days.value) !== 0) {
    $('#create-error').textContent = 'AmneziaWG را به‌تنهایی و برای یک نفر بساز؛ حجم و اعتبار را صفر (نامحدود) بگذار.';
    return;
  }
  try {
    await busy($('#create-submit'), async () => {
      await api('/api/awg/peers', {method:'POST', body:{name:f.elements.name.value}});
      $('#create-dialog').close();
      await loadAWGPeers();
    });
    toast('کانفیگ ساخته شد؛ فایل خصوصی .conf را از بخش AmneziaWG بگیر.');
  } catch(e) { $('#create-error').textContent = e.message; }
}, true);

document.addEventListener('click', async event => {
  const b = event.target.closest('[data-awg-delete]');
  if (!b) return;
  if (!await confirmAction('لغو دسترسی AmneziaWG', 'کلید این کاربر از سرور برداشته می‌شود.')) return;
  try {
    await busy(b, async () => { await api('/api/awg/peers/' + encodeURIComponent(b.dataset.awgDelete), {method:'DELETE'}); await loadAWGPeers(); });
    toast('دسترسی AmneziaWG لغو شد.');
  } catch(e) { toast(e.message, true); }
});
