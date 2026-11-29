// panel/static/nuevo.js — prueba de conexión del formulario de alta
//
// El botón es un submit con formaction="/diarios/probar", así que si este script
// no carga igual muestra el resultado (el panel lo renderiza del lado del
// servidor). Acá solo lo hacemos sin recargar la página.
(function () {
  var boton = document.getElementById('btn-probar');
  var salida = document.getElementById('prueba-res');
  if (!boton || !salida) return;

  function valor(id) {
    var el = document.getElementById(id);
    return el ? el.value.trim() : '';
  }

  function pintar(clase, texto) {
    salida.className = 'prueba-resultado ' + clase;
    salida.textContent = texto;
  }

  boton.addEventListener('click', async function (evento) {
    evento.preventDefault();

    var baseUrl = valor('base_url');
    var usuario = valor('usuario');
    var campoClave = document.getElementById('password');
    var password = campoClave ? campoClave.value : '';
    if (!baseUrl || !usuario || !password) {
      pintar('err', 'Completá dominio, usuario y contraseña para probar.');
      return;
    }

    boton.disabled = true;
    pintar('info', 'Probando login JWT…');
    try {
      var resp = await fetch('/api/probar', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ base_url: baseUrl, usuario: usuario, password: password })
      });
      var texto = await resp.text();
      var data = null;
      try { data = JSON.parse(texto); } catch (e) { data = null; }

      if (!data) {
        // Proxy, sesión vencida en HTML o error del servidor: que se vea el motivo.
        if (resp.status === 502 || resp.status === 503 || resp.status === 504) {
          pintar('err', 'El panel no llegó a responder (HTTP ' + resp.status + ' en la puerta de ' +
            'entrada). Suele pasar cuando el contenedor se acaba de reiniciar o el sitio tarda ' +
            'demasiado: esperá unos segundos y volvé a probar.');
          return;
        }
        pintar('err', 'El panel respondió HTTP ' + resp.status + ' sin datos. ' + texto.slice(0, 120));
        return;
      }
      if (resp.status === 401) {
        pintar('err', data.mensaje || 'Sesión vencida, volvé a entrar al panel.');
        return;
      }
      if (data.ok) {
        pintar('ok', 'Conexión OK' + (data.sitio ? ' — ' + data.sitio : '') + '. ' + (data.mensaje || ''));
      } else {
        pintar('err', (data.mensaje || 'No pude conectar.') + (data.estado ? ' [' + data.estado + ']' : ''));
      }
    } catch (e) {
      pintar('err', 'No pude consultar al panel: ' + e.message);
    } finally {
      boton.disabled = false;
    }
  });
})();
