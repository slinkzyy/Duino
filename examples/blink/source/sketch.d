module sketch;

import duino;

@nogc nothrow:

auto led = pin(13);

void setup() {
    serial(115200).println("Booted Duino Dlang -betterC firmware!");
    led.output;
}

void loop() {
    if (every(500.ms)) {
        led.toggle;
        serial(115200).println("LED toggled via Dlang UFCS!");
    }
}

mixin DuinoMain;
