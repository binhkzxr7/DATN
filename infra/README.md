# Hạ tầng Google Cloud & Script vận hành Cloud Shell (`infra/`)

Thư mục này lưu trữ toàn bộ cấu hình khởi tạo hạ tầng mạng SDN trên Google Cloud Platform (GCP) và các script điều phối, phục hồi, kiểm thử High Availability (HA) chạy từ Google Cloud Shell.

## 1. Khởi tạo hạ tầng GCP

| Tệp | Mô tả |
|---|---|
| `config_environment.txt` | Tập lệnh `gcloud compute` khởi tạo VPC `sdn-vpc` (`MTU 1500`), subnet Underlay `10.10.0.0/24`, firewall rules (nội bộ, quản trị, IAP SSH), 8 máy ảo thực nghiệm (`vm-controller`, `vm-spine1/2`, `vm-leaf1/2`, `vm-web`, `vm-client`, `vm-attacker`) và Cloud Router/Cloud NAT. |

## 2. Script vận hành trên Cloud Shell (`cloud-shell/`)

| Nhóm chức năng | Tệp | Mô tả |
|---|---|---|
| **Khôi phục & Chuẩn bị Lab** | `restore-sdn-lab-v2.sh` | Khôi phục trạng thái OpenFlow baseline (VXLAN, ECMP/BFD, kết nối Controller) sau khi bật/khởi động lại cụm VM. |
| | `recover-sdn-after-reboot.sh` | Quy trình phục hồi tổng hợp sau reboot: khôi phục SDN baseline, quy tắc Stage 1 và ARP health cho Leaf HA. |
| | `setup-attacker.sh` | Cấu hình đường hầm VXLAN (`VNI 2003`) kết nối `vm-attacker` vào `vm-leaf1` trong mạng phủ thử nghiệm. |
| **Triển khai Leaf HA (Staging)** | `preflight-leaf-ha.sh` | Kiểm tra tiền điều kiện (read-only) trên các VM trước khi cấu hình dự phòng tầng Leaf. |
| | `check-leaf-ha-ready.sh` | Điểm kiểm tra trạng thái hạ tầng baseline sẵn sàng cho bonding active-backup. |
| | `setup-leaf-peer-bfd.sh` | Kích hoạt giám sát BFD trên đường hầm VXLAN trực tiếp giữa `vm-leaf1` và `vm-leaf2` (`VNI 1001`). |
| | `setup-leaf-ha-forwarding-stage1.sh` | Cài đặt trước các quy tắc OpenFlow dự phòng (non-disruptive) cho cổng VXLAN dự phòng trên Leaf. |
| | `setup-leaf-health-arp.sh` | Thiết lập địa chỉ kiểm tra sức khỏe ARP cục bộ phục vụ theo dõi trạng thái Leaf failover. |
| | `stage-client-bond.sh` | Cấu hình giao diện `bond0` (active-backup) trên `vm-client` nối hai Leaf. |
| | `stage-web-bond.sh` | Cấu hình giao diện `bond0` (active-backup) trên `vm-web` nối hai Leaf. |
| | `sync-leaf-ha-flows.sh` | Kiểm tra (`status`) hoặc đồng bộ (`apply`) luật chuyển tiếp trực tiếp theo trạng thái active slave của `bond0`. |
| **Kiểm thử & Chẩn đoán** | `test-leaf-backup-paths.sh` | Kiểm thử cô lập đường truyền VXLAN dự phòng Client/Web bằng cookie tạm mà không thay đổi địa chỉ IP host. |
| | `test-client-bond-switchover.sh` | Kiểm thử chuyển mạch thủ công `bond0` của `vm-client` sang `vm-leaf2` và dọn dẹp quy tắc tạm sau khi xong. |
| | `test-web-bond-switchover.sh` | Kiểm thử chuyển mạch thủ công `bond0` của `vm-web` từ `vm-leaf2` sang `vm-leaf1` kèm khôi phục trạng thái cũ. |
| | `gcp_sdn_diagnostic.sh` | Thu thập nhật ký và thông số chẩn đoán toàn bộ 8 VM (chỉ đọc) phục vụ gỡ lỗi hạ tầng. |
