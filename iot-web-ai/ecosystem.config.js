module.exports = {
  apps: [
    {
      name: 'AI-CTL-server',
      script: 'server-control-tcp.js',
      instances: 1,
      autorestart: true,
      watch: false,
      max_memory_restart: '1G',
      env: {
        NODE_ENV: 'production',
        MQTT_USERNAME: '<your-user-ID>',
        MQTT_PASSWORD: '<your-Password>'
      }
    },
    {
      name: 'AI-STA-server',
      script: 'server-status-ws.js',
      instances: 1,
      autorestart: true,
      watch: false,
      max_memory_restart: '1G',
      env: {
        NODE_ENV: 'production',
        MQTT_USERNAME: '<your-user-ID>',
        MQTT_PASSWORD: '<your-Password>'
      }
    },
    {
      name: 'AI-CFG-server',
      script: 'server-config.js',
      instances: 1,
      autorestart: true,
      watch: false,
      max_memory_restart: '1G',
      env: {
        NODE_ENV: 'production',
        MQTT_USERNAME: '<your-user-ID>',
        MQTT_PASSWORD: '<your-Password>' 
      }
    }
  ]
};