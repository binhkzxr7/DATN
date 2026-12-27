# Ứng dụng học máy phát hiện và giảm thiểu tấn công DoS/DDoS bảo vệ SDN Controller

> **Đồ án tốt nghiệp Đại học**  
> **Tổng quan hệ thống:** Hệ thống giám sát telemetry đa tầng (**Open vSwitch 2.17.12** + **OpenDaylight 0.14.0** trên cụm 8 máy ảo Google Cloud kiến trúc Spine–Leaf, VXLAN, BFD Failover), kết hợp mô hình **Random Forest** (30 đặc trưng, cửa sổ trượt `10 s`) và cơ chế **giảm thiểu hai cấp tự động qua RESTCONF** (Cấp 1: chuyển thẳng bỏ qua Packet-In; Cấp 2: chặn chọn lọc nguồn tấn công kèm cơ chế giữ luật và hạ bậc an toàn).

---

## Kết quả thực nghiệm nổi bật

### 1. Hiệu năng phát hiện tấn công (25 phiên thực nghiệm · 8.011 cửa sổ · Kiểm định chéo LORO)

Mô hình được đánh giá bằng kiểm định chéo **Leave-One-Run-Out (LORO)** trên 25 phiên độc lập (Low-rate UDP, Pulsing, TCP SYN Flood, Flow Burst và lưu lượng hợp lệ Flash Crowd), bảo đảm không rò rỉ dữ liệu giữa các cửa sổ trượt chồng lấn.

| Phương pháp | Precision | Recall | F1 | FPR | ROC-AUC | PR-AUC | Báo động giả / giờ *(lọc 3/4)* |
|---|---:|---:|---:|---:|---:|---:|---:|
| Ngưỡng tĩnh Packet-In (`pin_mean`) | 0,748 | 0,991 | 0,853 | 0,417 | 0,995 | 0,997 | 2,53 *(FPR Flash Crowd = 1,000)* |
| Ngưỡng tĩnh tối ưu từng fold | 0,992 | 0,985 | 0,989 | 0,010 | 0,992 | 0,996 | 1,01 |
| Random Forest — Chỉ dùng lưu lượng (10 đặc trưng) | 0,995 | 0,988 | 0,992 | 0,006 | 0,995 | 0,997 | 0,00 |
| Random Forest — Chỉ dùng Controller (20 đặc trưng) | 0,976 | 0,981 | 0,978 | 0,030 | 0,998 | 0,999 | 8,59 |
| **Random Forest — Kết hợp đa tầng (30 đặc trưng)** | **0,998** | **0,993** | **0,995** | **0,002** | **0,998** | **0,999** | **0,00** *(sau lọc 3/4: F1 = 0,97 · FPR = 0,02)* |

- **Khả năng phân biệt Flash Crowd hợp lệ với tấn công:** Khi lưu lượng người dùng tăng đột biến (Flash Crowd), phương pháp ngưỡng Packet-In báo nhầm gần như toàn bộ phiên (`FPR = 1,000`), trong khi mô hình Random Forest kết hợp duy trì **0 báo động giả**.
- **Tổng quát hóa khi hoán đổi vai trò nguồn (huấn luyện R1–R3 → kiểm thử R4–R5):** Khi nguồn tấn công chuyển sang máy chưa từng xuất hiện trong tập huấn luyện (`.11`), mô hình vẫn đạt **F1 = 0,986**, **Precision = 1,000** và **FPR Flash Crowd = 0,000**.
- **Độ tin cậy vận hành thời gian thực:** Sau bộ lọc xác nhận `3/4` cửa sổ, hệ thống phát hiện **65/65 đợt tấn công** với độ trễ trung bình **4,18 s** và **0 báo động giả/giờ**.

![So sánh hiệu năng phân loại qua kiểm định chéo LORO](docs/figures/exp_methods.png)
*So sánh chỉ số F1, tỷ lệ báo nhầm trên Flash Crowd và khả năng phát hiện tấn công tốc độ thấp giữa các phương pháp.*

![Ma trận nhầm lẫn và đường cong ROC, Precision-Recall trên 8.011 cửa sổ](docs/figures/fig4_cm_roc_pr.png)
*Ma trận nhầm lẫn (`Accuracy = 99,50%`, `F1 = 0,9955`), đường cong ROC và Precision–Recall của mô hình Random Forest kết hợp trên 8.011 cửa sổ.*

![Tỷ lệ phát hiện theo từng kịch bản tấn công](docs/figures/exp_recall_by_attack.png)
*Tỷ lệ phát hiện (Recall) của các phương pháp trên 4 kịch bản tấn công: UDP tốc độ thấp, Ngắt quãng (Pulsing), TCP SYN Flood và Flow Burst.*

![Phân biệt Flash Crowd hợp lệ với tấn công](docs/figures/exp_timeline_flashcrowd.png)
*Diễn biến lưu lượng hợp lệ tăng đột biến (Flash Crowd): ngưỡng tĩnh Packet-In báo nhầm liên tục, còn mô hình RF kết hợp giữ trạng thái bình thường.*

---

### 2. Đối chiếu 8 thuật toán học máy & phân tích đóng góp đặc trưng

Trên cùng tập dữ liệu 8.011 cửa sổ, 30 đặc trưng kết hợp và giao thức kiểm định LORO:
- **Random Forest** dẫn đầu về **F1 (0,995)** và là mô hình duy nhất đạt đồng thời **0 báo động giả/giờ**, **FPR Flash Crowd = 0,000** và độ trễ phát hiện thấp nhất (**4,18 s**).
- Chi phí suy luận đo trực tiếp trên `vm-controller` (`e2-standard-4`) đạt **23,4 ms/cửa sổ**, chỉ chiếm **1,17%** ngân sách chu kỳ lấy mẫu `2 s`.
- Bốn đặc trưng mặt phẳng dữ liệu đứng đầu (tỷ lệ gói phản hồi chiều về `0,286`, số gói trung bình mỗi luồng `0,179`, số luồng hoạt động cực đại `0,106` và trung bình `0,075`) đóng góp **64,5%** tổng mức giảm hỗn tạp của mô hình.

![So sánh F1-score và tốc độ suy luận của 8 thuật toán](docs/figures/cmp_models.png)
*Đối chiếu chỉ số F1 (kèm khoảng biến thiên giữa các lần chạy) và thời gian suy luận đơn luồng trong chu kỳ 2.000 ms.*

![Mức độ đóng góp của 15 đặc trưng hàng đầu](docs/figures/exp_feature_importance.png)
*Xếp hạng 15 đặc trưng quan trọng nhất trong mô hình Random Forest kết hợp 30 đặc trưng.*

---

### 3. Hiệu quả giảm thiểu hai cấp thời gian thực qua RESTCONF (7 cặp đối chứng)

Hệ thống kết hợp học nền thích nghi EWMA, quy kết nguồn vượt ngưỡng và cài đặt quy tắc OpenFlow hai cấp qua RESTCONF (Cấp 1 ưu tiên `700`; Cấp 2 ưu tiên `800`). Bảng dưới tổng hợp kết quả trung bình trên các pha tấn công giữa phiên không bảo vệ và phiên có mô-đun **SDNGuard**:

| Kịch bản đối chứng | Packet-In (gói/s) | CPU ODL (%) | Độ trễ RESTCONF (ms) | HTTP người dùng (ms) | HTTP thành công |
|---|---:|---:|---:|---:|---:|
| **Low-rate UDP** (`A04-M4` vs `A04-R1`) | 26,0 → 2,5 **(-90%)** | 12,7 → 9,1 **(-29%)** | 64,5 → 36,1 **(-44%)** | 5,7 → 5,6 (-1%) | 1,00 → 1,00 |
| **Pulsing** (`A05-M2` vs `A05-R1`) | 70,7 → 6,2 **(-91%)** | 17,0 → 9,7 **(-43%)** | 87,5 → 40,6 **(-54%)** | 5,2 → 5,9 (+13%) | 1,00 → 1,00 |
| **TCP SYN Flood** (`A06-M3` vs `A06-R1`) | 348,1 → 5,7 **(-98%)** | 44,7 → 9,6 **(-79%)** | 288,4 → 39,0 **(-86%)** | 24,2 → 5,5 **(-77%)** | 1,00 → 1,00 |
| **Flow Burst** (`A07-M3` vs `A07-R1`) | 125,0 → 3,4 **(-97%)** | 24,6 → 9,1 **(-63%)** | 161,4 → 36,9 **(-77%)** | 23,2 → 5,4 **(-77%)** | 1,00 → 1,00 |
| **Flash Crowd** (`N04-M2` vs `N04-R1`) | 111,7 → 107,6 (-4%) | 22,7 → 21,5 (-6%) | 93,7 → 90,2 (-4%) | 5,2 → 5,3 (+2%) | 1,00 → 1,00 |

- **Pha đỉnh TCP SYN Flood (`P3` trong `A06-M3`):** Packet-In giảm từ **574,1 → 2,1 gói/s (-100%)**, CPU ODL giảm từ **64,3% → 8,8% (-86%)**, độ trễ RESTCONF giảm từ **461,2 → 35,5 ms (-92%)**, đồng thời kéo độ trễ HTTP người dùng hợp lệ từ **62,2 → 5,6 ms (-91%)**.
- **An toàn dịch vụ & hoán đổi vai trò nguồn:** Luật Cấp 1 có hiệu lực trên chuyển mạch sau **8,3–16,7 s**; ghi nhận **0 lần chặn nhầm (`Drop = 0`)** người dùng hợp lệ độc lập trên toàn bộ 7 cặp đối chứng và **0 lần can thiệp** trên Flash Crowd. Khi hoán đổi nguồn tấn công sang `.11` (`A04-S2`, `A06-S2`), hệ thống giảm **94%–99%** Packet-In và tự động hạ bậc sau **52,2–74,7 s** khi tấn công kết thúc.

![Tổng hợp hiệu quả giảm thiểu trên 5 kịch bản chuẩn](docs/figures/mit_summary.png)
*Tổng hợp hiệu quả giảm tải Packet-In, CPU ODL, độ trễ RESTCONF và độ trễ HTTP người dùng khi bật mô-đun SDNGuard.*

![Đối chứng kịch bản tấn công TCP SYN Flood](docs/figures/mit_synflood.png)
*Diễn biến đối chứng kịch bản TCP SYN Flood: không giảm thiểu so với có mô-đun SDNGuard.*

![Thử nghiệm hoán đổi vai trò nguồn TCP SYN Flood](docs/figures/mit_synflood_roleswap.png)
*Thử nghiệm hoán đổi vai trò nguồn tấn công sang `.11`: cô lập đúng nguồn mới kèm cơ chế hạ bậc khi tấn công dừng.*

![Giao diện giám sát và giảm thiểu trực tiếp SDNGuard](docs/figures/12_ai_drop_l2_leaf1_rules.png)
*Giao diện SDNGuard vận hành trực tiếp trên lab GCP: kích hoạt Cấp 2 Drop cho nguồn tấn công `.13`, Packet-In còn `1 gói/s`, CPU `4%`, người dùng `.11` truy cập Web bình thường (`200 · 6,2 ms`).*
