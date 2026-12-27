# Ứng dụng học máy phát hiện và giảm thiểu tấn công DoS/DDoS bảo vệ SDN Controller

> **Đồ án tốt nghiệp Đại học**  
> **Tổng quan hệ thống:** Hệ thống giám sát telemetry đa tầng (**Open vSwitch 2.17.12** + **OpenDaylight 0.14.0** trên cụm 8 máy ảo Google Cloud kiến trúc Spine–Leaf, VXLAN, BFD Failover), kết hợp mô hình **Random Forest** (30 đặc trưng, cửa sổ trượt `10 s`) để phát hiện bất thường và **giảm thiểu hai cấp tự động qua RESTCONF** (Cấp 1: chuyển thẳng bỏ qua Packet-In; Cấp 2: chặn chọn lọc nguồn tấn công kèm cơ chế giữ luật và hạ bậc an toàn).

---

## Kết quả thực nghiệm nổi bật

### 1. Hiệu năng phát hiện tấn công (25 phiên thực nghiệm · 8.011 cửa sổ · Kiểm định chéo LORO)

Mô hình được đánh giá bằng kiểm định chéo **Leave-One-Run-Out (LORO)** trên 25 phiên độc lập (Low-rate, Pulsing, TCP SYN Flood, Flow Burst và Flash Crowd hợp lệ), bảo đảm không rò rỉ dữ liệu giữa các cửa sổ trượt chồng lấn.

| Phương pháp | Precision | Recall | F1 | FPR | ROC-AUC | PR-AUC | Báo động giả / giờ *(lọc 3/4)* |
|---|---:|---:|---:|---:|---:|---:|---:|
| Ngưỡng tĩnh Packet-In (`pin_mean`) | 0,748 | 0,991 | 0,853 | 0,417 | 0,995 | 0,997 | 2,53 *(FPR Flash Crowd = 1,000)* |
| Ngưỡng tĩnh tối ưu từng fold | 0,992 | 0,985 | 0,989 | 0,010 | 0,992 | 0,996 | 1,01 |
| Random Forest — Traffic-only (10 đặc trưng) | 0,995 | 0,988 | 0,992 | 0,006 | 0,995 | 0,997 | 0,00 |
| Random Forest — Controller-aware (20 đặc trưng) | 0,976 | 0,981 | 0,978 | 0,030 | 0,998 | 0,999 | 8,59 |
| **Random Forest — Kết hợp đa tầng (30 đặc trưng)** | **0,998** | **0,993** | **0,995** | **0,002** | **0,998** | **0,999** | **0,00** *(sau lọc 3/4: F1 = 0,97 · FPR = 0,02)* |

- **Khả năng tổng quát hóa khi tráo vai máy (huấn luyện R1–R3 → kiểm thử R4–R5):** Khi hoán đổi nguồn tấn công sang máy chưa từng xuất hiện trong tập huấn luyện (`.11`), mô hình vẫn đạt **F1 = 0,986**, **Precision = 1,000**, **FPR Flash Crowd = 0,000**.
- **Độ tin cậy vận hành thời gian thực:** Sau bộ lọc xác nhận `3/4` cửa sổ, hệ thống phát hiện đầy đủ **65/65 đợt tấn công** với độ trễ trung bình **4,18 s** và **0 báo động giả/giờ** trên tập đánh giá.

![So sánh hiệu năng giữa các phương pháp theo kiểm định chéo LORO](reports/figures/exp_methods.png)
*Hình 1. So sánh chỉ số F1, tỷ lệ báo nhầm trên lưu lượng Flash Crowd hợp lệ và khả năng phát hiện tấn công tốc độ thấp (LORO).*

![Tỷ lệ phát hiện (Recall) theo từng loại tấn công](reports/figures/exp_recall_by_attack.png)
*Hình 2. Tỷ lệ phát hiện (Recall) của từng phương pháp trên 4 kịch bản tấn công: Low-rate, Pulsing, TCP SYN Flood và Flow Burst.*

---

### 2. Đối chiếu 8 thuật toán học máy & phân tích đóng góp đặc trưng

Trên cùng tập dữ liệu 8.011 cửa sổ, 30 đặc trưng kết hợp và giao thức LORO:
- **Random Forest** đạt **F1 cao nhất (0,995)**, đồng thời là mô hình duy nhất đạt đồng thời **0 báo động giả/giờ**, **FPR Flash Crowd = 0,000** và độ trễ phát hiện thấp nhất (**4,18 s**).
- Thời gian suy luận đo trực tiếp trên `vm-controller` (`e2-standard-4`) đạt **23,4 ms/cửa sổ**, chỉ chiếm **1,17%** ngân sách chu kỳ lấy mẫu `2 s`.
- Bốn đặc trưng mặt phẳng dữ liệu đứng đầu (`dp_reply_mean` = 0,286, `dp_ppf_mean` = 0,179, `dp_flows_max` = 0,106, `dp_flows_mean` = 0,075) đóng góp **64,5%** tổng độ quan trọng giảm hỗn tạp, cho thấy giá trị cốt lõi của telemetry hai chiều tại chuyển mạch biên.

![So sánh 8 thuật toán học máy về F1 và thời gian suy luận](reports/figures/cmp_models.png)
*Hình 3. Đối chiếu 8 mô hình theo F1 (kèm khoảng tin cậy 95%) và chi phí suy luận đơn luồng trong ngân sách 2.000 ms.*

![Độ quan trọng của 15 đặc trưng hàng đầu trong mô hình Random Forest](reports/figures/exp_feature_importance.png)
*Hình 4. Xếp hạng 15 đặc trưng có đóng góp cao nhất trong mô hình Random Forest kết hợp 30 đặc trưng.*

---

### 3. Hiệu quả giảm thiểu hai cấp thời gian thực qua RESTCONF (7 cặp đối chứng)

Hệ thống kết hợp học nền thích nghi EWMA, quy kết nguồn vượt ngưỡng và triển khai rule OpenFlow hai cấp qua RESTCONF (Cấp 1 ưu tiên `700`; Cấp 2 ưu tiên `800`). Bảng dưới tổng hợp kết quả trung bình trên các pha tấn công giữa phiên không bảo vệ (`R1`) và phiên có module bảo vệ (`M`):

| Kịch bản đối chứng | Packet-In (pps) | CPU ODL (%) | Độ trễ RESTCONF (ms) | HTTP người dùng (ms) | HTTP thành công |
|---|---:|---:|---:|---:|---:|
| **A04 Low-rate** (`A04-M4` vs `A04-R1`) | 26,0 → 2,5 **(-90%)** | 12,7 → 9,1 **(-29%)** | 64,5 → 36,1 **(-44%)** | 5,7 → 5,6 (-1%) | 1,00 → 1,00 |
| **A05 Pulsing** (`A05-M2` vs `A05-R1`) | 70,7 → 6,2 **(-91%)** | 17,0 → 9,7 **(-43%)** | 87,5 → 40,6 **(-54%)** | 5,2 → 5,9 (+13%) | 1,00 → 1,00 |
| **A06 TCP SYN Flood** (`A06-M3` vs `A06-R1`) | 348,1 → 5,7 **(-98%)** | 44,7 → 9,6 **(-79%)** | 288,4 → 39,0 **(-86%)** | 24,2 → 5,5 **(-77%)** | 1,00 → 1,00 |
| **A07 Flow Burst** (`A07-M3` vs `A07-R1`) | 125,0 → 3,4 **(-97%)** | 24,6 → 9,1 **(-63%)** | 161,4 → 36,9 **(-77%)** | 23,2 → 5,4 **(-77%)** | 1,00 → 1,00 |
| **N04 Flash Crowd** (`N04-M2` vs `N04-R1`) | 111,7 → 107,6 (-4%) | 22,7 → 21,5 (-6%) | 93,7 → 90,2 (-4%) | 5,2 → 5,3 (+2%) | 1,00 → 1,00 |

- **Bảo vệ Controller ở pha đỉnh TCP SYN Flood (`P3` trong `A06-M3`):** Packet-In giảm từ **574,1 → 2,1 pps (-100%)**, CPU ODL giảm từ **64,3% → 8,8% (-86%)**, độ trễ RESTCONF giảm từ **461,2 → 35,5 ms (-92%)**, đồng thời kéo độ trễ HTTP của người dùng hợp lệ từ **62,2 → 5,6 ms (-91%)**.
- **An toàn dịch vụ & khả năng thích ứng nguồn mới:** Rule Cấp 1 có hiệu lực trên switch sau **8,3–16,7 s**; ghi nhận **0 lần chặn nhầm (`Drop = 0`)** người dùng hợp lệ độc lập trên toàn bộ 7 cặp đối chứng và **0 lần can thiệp nhầm** trên Flash Crowd `N04`. Trong thử nghiệm tráo vai sang máy `.11` (`A04-S2`, `A06-S2`), module giảm **94%–99%** Packet-In và tự động hạ bậc sau **52,2–74,7 s** khi tấn công kết thúc.

![Tổng hợp hiệu quả giảm thiểu trên 5 kịch bản](reports/figures/mit_summary.png)
*Hình 5. Tổng hợp mức cải thiện Packet-In, CPU OpenDaylight, độ trễ RESTCONF và độ trễ HTTP người dùng khi kích hoạt module giảm thiểu.*

![Diễn biến giảm thiểu TCP SYN Flood A06-M3 so với A06-R1](reports/figures/mit_A06-M3.png)
*Hình 6. Diễn biến theo thời gian trong kịch bản TCP SYN Flood (`A06-M3` có bảo vệ so với `A06-R1` không bảo vệ).*

![Diễn biến giảm thiểu TCP SYN Flood tráo vai A06-S2 so với A06-R4](reports/figures/mit_A06-S2.png)
*Hình 7. Khả năng thích ứng khi nguồn tấn công đổi sang máy `.11` (`A06-S2` so với `A06-R4`): cô lập đúng nguồn mới và bảo toàn người dùng `.13`.*
