/*
ESP32-C3 | NimBLE-Arduino
方案A：BLE Modem Sleep + 自动 LightSleep
特性：
- BLE 保持连接在线，主机随时下发指令
- 空闲释放PM锁，自动进入LightSleep；BLE连接事件自动唤醒CPU
- 支持GATT读写 + Notify
- 适配硬件：3.7V锂电 + TP4056(去LED) + ME6211 LDO，移除CH340、板载LED
注意：
- 禁止 delay() 长延时阻塞；阻塞会阻止休眠
- 连接间隔参数只是建议值，最终由BLE主机（HA网关/手机）决定
*/
/*
ESP32-C3 NimBLE 低功耗BLE
适配：arduino-esp32 3.3.12 + NimBLE-Arduino 2.6.0
电源管理：LightSleep，连接时禁止休眠，断开后允许休眠
*/

#include <NimBLEDevice.h>
#include "esp_pm.h"

#define SERVICE_UUID        "6E400001-B5A3-5378-0590-FB407B5E5C99"
#define CHAR_RX_UUID        "6E400002-B5A3-5378-0590-FB407B5E5C99"
#define CHAR_TX_UUID        "6E400003-B5A3-5378-0590-FB407B5E5C99"

static NimBLEServer* pServer;
static NimBLECharacteristic* pCharaTx;
static NimBLECharacteristic* pCharaRx;

static bool isConnected = false;
esp_pm_lock_handle_t pm_lock = nullptr;

// 连接回调
class ServerCallbacks: public NimBLEServerCallbacks {
    void onConnect(NimBLEServer* pServer, NimBLEConnInfo& connInfo) override {
        isConnected = true;
        // 获取PM锁，禁止进入light sleep
        if(pm_lock){
            esp_pm_lock_acquire(pm_lock);
        }
    };

    void onDisconnect(NimBLEServer* pServer, NimBLEConnInfo& connInfo, int reason) override {
        isConnected = false;
        if(pm_lock){
            esp_pm_lock_release(pm_lock);
        }
        pServer->startAdvertising();
    }
};

// 接收特征回调
class CharaRxCallbacks: public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic* pChara, NimBLEConnInfo& connInfo) override {
        std::string value = pChara->getValue();
        if(value.empty()) return;

        Serial.print("收到BLE指令: ");
        Serial.println(value.c_str());

        pCharaTx->setValue(value);
        pCharaTx->notify();
    }
};

// GPIO防漏电
void setupGpioLeakagePrevent()
{
    for(int gp=0; gp<=21; gp++){
        pinMode(gp, INPUT);
        gpio_reset_pin((gpio_num_t)gp);
        gpio_pullup_dis((gpio_num_t)gp);
        gpio_pulldown_dis((gpio_num_t)gp);
        gpio_hold_en((gpio_num_t)gp);
    }
}

void setup() {
    Serial.begin(115200);
    delay(100);
    setupGpioLeakagePrevent();

    // ========== 新版ESP-IDF5 PM配置 ==========
    esp_pm_config_t pm_cfg{};
    pm_cfg.max_freq_mhz = 80;
    pm_cfg.min_freq_mhz = 20;
    pm_cfg.light_sleep_enable = true;
    ESP_ERROR_CHECK(esp_pm_configure(&pm_cfg));
    // 新版：创建APB_FREQ_MAX锁（替代原来的light sleep锁）
    ESP_ERROR_CHECK(esp_pm_lock_create(ESP_PM_APB_FREQ_MAX, 0, "ble_lock", &pm_lock));

    // ========== NimBLE初始化 ==========
    NimBLEDevice::init("ESP32C3-Nimble-LP");
    NimBLEDevice::setPower(ESP_PWR_LVL_P9);

    pServer = NimBLEDevice::createServer();
    pServer->setCallbacks(new ServerCallbacks());

    NimBLEService* pSvc = pServer->createService(SERVICE_UUID);

    pCharaTx = pSvc->createCharacteristic(
        CHAR_TX_UUID,
        NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY
    );
    // 2.6.0 不再用 new NimBLE2902(); 开启NOTIFY属性自动处理

    pCharaRx = pSvc->createCharacteristic(
        CHAR_RX_UUID,
        NIMBLE_PROPERTY::WRITE
    );
    pCharaRx->setCallbacks(new CharaRxCallbacks());

    pSvc->start();

    // ========== 广播配置（适配2.6.0新版API） ==========
    NimBLEAdvertising* pAdv = NimBLEDevice::getAdvertising();
    pAdv->addServiceUUID(SERVICE_UUID);
    // 删掉报错的 setScanResponseData 这一行，不需要额外配置扫描响应
    pServer->startAdvertising();

    Serial.println("BLE启动成功，等待连接");
    Serial.println("LightSleep已开启，连接时锁定休眠");
}

void loop() {
    if(isConnected){
        // 业务代码放这里
    }
    delay(100);
}
