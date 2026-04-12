# Smart Health Monitor & Alert System

## 📋 Project Overview

The **Smart Health Monitor** is an integrated hardware solution centered around the **Raspberry Pi Zero (RP2040-based)**. It is designed to collect, process, and alert on critical health metrics such as blood oxygen saturation ($SpO_2$) and body temperature.

The system features robust power management for portability and multiple communication protocols (I2C, UART, One-Wire) for sensor integration and data logging.

---

## 🛠 Hardware Architecture

The circuit is divided into five functional blocks:

### 1. Microcontroller & Processing Core
* **Raspberry Pi Zero (U1):** The primary processing unit. Manages sensor polling, wireless data transmission, and system logic.
* **RTC Connector (J4):** Support for Real-Time Clock modules to ensure accurate timestamping for medical logs.
* **SPO2 Adapter (J2):** Logical interface for connecting external finger-clip probes (e.g., MAX30102 based).

### 2. Sensor Interfaces
* **DS18B20 (U3):** Digital temperature sensor using the One-Wire protocol. Includes a $4.7k\Omega$ pull-up resistor (R5) for signal stability.
* **INA219 (U2):** High-side current and voltage monitor via I2C. Uses a $0.1\Omega$ shunt (R8) to monitor system power consumption.
* **Input LSI:** Specialized interface for baby alarm notifications.

### 3. Power Management
* **TP4056 (U4):** Lithium-ion battery charger with integrated protection.
    * **Status LEDs:** Red (D3) for charging; Green (D4) for fully charged.
    * **Charge Rate:** Configured via R11 (e.g., $1k\Omega$ for $1A$ charging).
* **Power Input:** MicroUSB (J1) provides 5V for charging and system operation.
* **Regulation:** Integrated filtering (L1, C1-C4) ensures stable $3.3V$ and $5V$ rails.

### 4. Output & Indicators
* **Audible Alerts:** A piezo buzzer (BZ1) driven by an NPN transistor (Q1) for high-priority alarms.
* **Visual Cues:** Status LEDs (D1 Green, D2 Red) for power and error states.
* **Thermal Management:** 2-pin Fan Connector (J6) for active cooling during high CPU loads.

### 5. Communication & Expansion
* **ADM207EARZ (U5):** RS-232 transceiver for serial communication with external PCs or industrial medical equipment.
* **Expansion Shield (J7):** Full header access for additional Raspberry Pi compatible modules.

---

## 🔌 Pin Mapping (Reference)

| Component | Interface | RPi Zero Pins | Description |
| :--- | :--- | :--- | :--- |
| **I2C Bus** | I2C | GP0 (SDA), GP1 (SCL) | Connects RTC, INA219, and SPO2 |
| **DS18B20** | One-Wire | GP4 | Temperature Data |
| **Buzzer** | PWM | GPIO (via Q1) | Alarm Output |
| **Serial** | UART | TX / RX | Connected to ADM207EARZ |

---

## 📐 Electrical Specifications

* **Logic Level:** $3.3V$ DC
* **Input Voltage:** $5V$ (via MicroUSB)
* **Battery Support:** $3.7V$ Li-ion / Li-Po
* **Filtering:** Decoupling capacitors ($C1-C8$) and Inductor ($L1$) used to minimize signal noise.

---

## 📝 Usage Notes

> [!IMPORTANT]
> This project documentation refers to the logical schematic. Always verify pin assignments against the specific datasheet of your Raspberry Pi Zero revision before soldering.

1. **Firmware:** Ensure the One-Wire and I2C interfaces are enabled in the Pi configuration.
2. **Calibration:** The INA219 shunt resistor value ($0.1\Omega$) must be defined in your code for accurate current readings.
3. **Safety:** The TP4056 handles battery protection, but ensure proper ventilation when charging at high currents.