// Mostra os avisos da loja com o Gestor (web) fechado — inclusive no iPhone,
// com o site salvo na Tela de Início. O próprio SDK exibe a notificação quando
// a mensagem traz `notification`; o toque abre o link de `webpush.fcm_options`
// (definido no workflow n8n "Notificacao - Push FCM").
//
// Os valores abaixo são os mesmos de `DefaultFirebaseOptions.web` em
// lib/firebase_options.dart (públicos, do app Web no console do Firebase).

// Toque na notificação (INARI, 03/12): o Gestor web está em mais de um
// endereço (app.inari.lukz.com.br e gestor.deliverypetexpress.com.br) e o SDK
// ignora o toque quando o link é de outro endereço. Aqui o link é aberto
// sempre no endereço em que este Gestor está instalado (mesmo caminho e
// ?notificacao=), com o mesmo comportamento do SDK: foca a janela aberta e
// avisa o app, ou abre uma nova. Registrado antes do SDK, que fica de fora.
self.addEventListener('notificationclick', (event) => {
  const msg = event.notification && event.notification.data && event.notification.data.FCM_MSG;
  if (!msg || event.action) return;
  event.stopImmediatePropagation();
  event.notification.close();
  const link = (msg.fcmOptions && msg.fcmOptions.link) ||
    (msg.notification && msg.notification.click_action) || '/';
  let destino = self.location.origin + '/';
  try {
    const u = new URL(link, self.location.href);
    destino = self.location.origin + u.pathname + u.search + u.hash;
  } catch (_) { /* link inválido: abre o início */ }
  event.waitUntil((async () => {
    const janelas = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    let janela = janelas.find((c) => new URL(c.url, self.location.href).host === self.location.host);
    if (janela) {
      janela = await janela.focus();
    } else {
      janela = await self.clients.openWindow(destino);
      await new Promise((r) => setTimeout(r, 3000));
    }
    if (janela) {
      msg.messageType = 'notification-clicked';
      msg.isFirebaseMessaging = true;
      janela.postMessage(msg);
    }
  })());
});

importScripts('https://www.gstatic.com/firebasejs/10.13.2/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/10.13.2/firebase-messaging-compat.js');

const config = {
  apiKey: 'AIzaSyAEVl5tYM0h-Pf4L5wyTNgo7CAXy4Zj52Y',
  appId: '1:380570421425:web:9c64ac6c91d09fa250fa90',
  messagingSenderId: '380570421425',
  projectId: 'deliverypet-6d0e7',
  authDomain: 'deliverypet-6d0e7.firebaseapp.com',
  storageBucket: 'deliverypet-6d0e7.firebasestorage.app',
};

if (config.appId) {
  firebase.initializeApp(config);
  firebase.messaging();
}
