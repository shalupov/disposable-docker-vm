[Unit]
Description=Disposable Docker VM for Testcontainers (__VM_NAME__)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=__TARGET_DIR__
ExecStart=__TARGET_DIR__/scripts/start-vm.sh --name __VM_NAME__
ExecStop=__TARGET_DIR__/scripts/destroy-vm.sh --name __VM_NAME__
TimeoutStartSec=20min
TimeoutStopSec=5min
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
