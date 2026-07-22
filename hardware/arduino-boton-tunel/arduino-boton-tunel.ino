/*
 * boton-tunel.ino — Botón físico de corte del enlace sede <-> nube.
 *
 * Arduino Nano. Un contacto entre D2 y GND simula la caída del enlace: mientras
 * esté cerrado, el host suspende el túnel SSH; al abrirlo, lo restablece.
 *
 * Cableado (solo protoboard y jumpers, sin componentes extra):
 *   D2  ---- jumper ----\
 *                        )  juntar las puntas = "botón pulsado"
 *   GND ---- jumper ----/
 *
 * Se usa INPUT_PULLUP: la resistencia interna mantiene D2 en alto (1) cuando el
 * contacto está abierto, y cae a bajo (0) al unirlo con GND. Por eso la lógica
 * está invertida respecto a lo intuitivo.
 *
 * Protocolo serie (9600 baudios, líneas terminadas en \n):
 *   BOOT        al arrancar
 *   DOWN        el contacto se acaba de cerrar  -> cortar el túnel
 *   UP          el contacto se acaba de abrir   -> restablecer el túnel
 *   STATE:0|1   latido cada segundo (0 = pulsado, 1 = suelto)
 *
 * El latido permite que el host se resincronice si se perdió algún evento o si
 * el programa del host se reinició con el contacto ya cerrado.
 */

const uint8_t PIN_BOTON = 2;
const uint8_t PIN_LED   = LED_BUILTIN;   // testigo visual del estado
const unsigned long ANTIRREBOTE_MS = 40; // los contactos mecánicos "rebotan"
const unsigned long LATIDO_MS      = 1000;

int  estadoEstable    = HIGH;   // HIGH = suelto (contacto abierto)
int  ultimaLectura    = HIGH;
unsigned long tCambio = 0;
unsigned long tLatido = 0;

void setup() {
  pinMode(PIN_BOTON, INPUT_PULLUP);
  pinMode(PIN_LED, OUTPUT);
  digitalWrite(PIN_LED, LOW);
  Serial.begin(9600);
  while (!Serial) { ; }
  Serial.println("BOOT");
}

void loop() {
  int lectura = digitalRead(PIN_BOTON);

  // Antirrebote: solo se acepta un cambio que se mantenga estable.
  if (lectura != ultimaLectura) {
    tCambio = millis();
    ultimaLectura = lectura;
  }

  if ((millis() - tCambio) > ANTIRREBOTE_MS && lectura != estadoEstable) {
    estadoEstable = lectura;
    if (estadoEstable == LOW) {          // contacto cerrado -> enlace caído
      digitalWrite(PIN_LED, HIGH);
      Serial.println("DOWN");
    } else {                             // contacto abierto -> enlace restablecido
      digitalWrite(PIN_LED, LOW);
      Serial.println("UP");
    }
  }

  if (millis() - tLatido >= LATIDO_MS) { // estado periódico, por si se perdió un evento
    tLatido = millis();
    Serial.print("STATE:");
    Serial.println(estadoEstable == LOW ? 0 : 1);
  }
}
