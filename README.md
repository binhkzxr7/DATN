# Ứng dụng học máy phát hiện và giảm thiểu tấn công DoS/DDoS bảo vệ SDN Controller

Đồ án tốt nghiệp Đại học (Nhóm 54 — PTIT). Hệ thống giám sát telemetry đa tầng (mặt phẳng dữ liệu Open vSwitch + mặt phẳng điều khiển OpenDaylight 0.14.0 trên 8 VM Google Cloud), sử dụng **Random Forest (30 đặc trưng, cửa sổ trượt 10 s)** để phát hiện bất thường và **giảm thiểu hai cấp tự động qua RESTCONF** (Cấp 1: chuyển thẳng bỏ qua Packet-In; Cấp 2: chặn chọn lọc nguồn chính kèm hạ bậc an toàn).

---

## Kết quả nổi bật

### 1. Chất lượng phát hiện tấn công (25 phiên thực nghiệm, 8.011 cửa sổ, kiểm định chéo LORO)

| Phương pháp | Precision | Recall | F1 | FPR | ROC-AUC | PR-AUC | Báo động giả / giờ (sau lọc 3/4) |
|---|---:|---:|---:|---:|---:|---:|---:|
| Ngưỡng Packet-In (`pin_mean`) | 0,748 | 0,991 | 0,853 | 0,417 | 0,995 | 0,997 | 2,53 *(FPR Flash Crowd = 1,000)* |
| Ngưỡng tốt nhất (mạnh nhất) | 0,992 | 0,985 | 0,989 | 0,010 | 0,992 | 0,996 | 1,01 |
| RF traffic-only (10 đặc trưng) | 0,995 | 0,988 | 0,992 | 0,006 | 0,995 | 0,997 | 0,00 |
| RF controller-aware (20 đặc trưng) | 0,976 | 0,981 | 0,978 | 0,030 | 0,998 | 0,999 | 8,59 |
| **RF kết hợp (30 đặc trưng)** | **0,998** | **0,993** | **0,995** | **0,002** | **0,998** | **0,999** | **0,00** *(sau lọc 3/4: F1 = 0,97, FPR = 0,02)* |

- **Khả năng tổng quát hóa khi tráo vai máy (huấn luyện R1–R3 → kiểm thử R4–R5):** nguồn tấn công đổi sang máy chưa từng thấy (`.11`) vẫn đạt **F1 = 0,986**, **Precision = 1,000**, **FPR Flash Crowd = 0,000**.
- **Phát hiện đầy đủ 65/65 đợt tấn công** sau bộ xác nhận 3/4 với độ trễ phát hiện trung bình **4,18 s**.

![So sánh phương pháp theo kiểm định chéo LORO](reports/figures/exp_methods.png)

![Tỷ lệ bắt được theo từng loại tấn công](reports/figures/exp_recall_by_attack.png)

---

### 2. So sánh 8 thuật toán học máy & đóng góp đặc trưng

- Trên cùng bộ 30 đặc trưng kết hợp và giao thức LORO (8.011 cửa sổ), **Random Forest** đứng đầu về F1 (**0,995**), đồng thời là mô hình duy nhất đạt **0 báo động giả/giờ**, **FPR Flash Crowd = 0,000** và độ trễ phát hiện thấp nhất (**4,18 s**).
- Suy luận trực tiếp trên `vm-controller` (`e2-standard-4`) mất **23,4 ms/cửa sổ** (~1,17% ngân sách chu kỳ lấy mẫu 2 s).
- Bốn đặc trưng mặt phẳng dữ liệu đứng đầu (`dp_reply_mean` = 0,286, `dp_ppf_mean` = 0,179, `dp_flows_max` = 0,106, `dp_flows_mean` = 0,075) đóng góp **64,5%** độ quan trọng giảm hỗn tạp.

![So sánh 8 thuật toán học máy](reports/figures/cmp_models.png)

![Độ quan trọng 15 đặc trưng hàng đầu](reports/figures/exp_feature_importance.png)

---

### 3. Hiệu quả giảm thiểu hai cấp thời gian thực qua RESTCONF (7 cặp đối chứng)

| Kịch bản đối chứng | Packet-In (pps) | CPU ODL (%) | Độ trễ RESTCONF (ms) | HTTP người dùng (ms) | HTTP thành công |
|---|---:|---:|---:|---:|---:|
| **A04 Low-rate** (A04-M4 vs A04-R1) | 26,0 → 2,5 **(-90%)** | 12,7 → 9,1 **(-29%)** | 64,5 → 36,1 **(-44%)** | 5,7 → 5,6 (-1%) | 1,00 → 1,00 |
| **A05 Pulsing** (A05-M2 vs A05-R1) | 70,7 → 6,2 **(-91%)** | 17,0 → 9,7 **(-43%)** | 87,5 → 40,6 **(-54%)** | 5,2 → 5,9 (+13%) | 1,00 → 1,00 |
| **A06 TCP SYN Flood** (A06-M3 vs A06-R1) | 348,1 → 5,7 **(-98%)** | 44,7 → 9,6 **(-79%)** | 288,4 → 39,0 **(-86%)** | 24,2 → 5,5 **(-77%)** | 1,00 → 1,00 |
| **A07 Flow Burst** (A07-M3 vs A07-R1) | 125,0 → 3,4 **(-97%)** | 24,6 → 9,1 **(-63%)** | 161,4 → 36,9 **(-77%)** | 23,2 → 5,4 **(-77%)** | 1,00 → 1,00 |
| **N04 Flash Crowd** (N04-M2 vs N04-R1) | 111,7 → 107,6 (-4%) | 22,7 → 21,5 (-6%) | 93,7 → 90,2 (-4%) | 5,2 → 5,3 (+2%) | 1,00 → 1,00 |

- **Pha đỉnh TCP SYN Flood (P3 trong A06-M3):** Packet-In giảm từ **574,1 → 2,1 pps (-100%)**, CPU controller giảm từ **64,3% → 8,8% (-86%)**, độ trễ RESTCONF giảm từ **461,2 → 35,5 ms (-92%)**, và độ trễ HTTP người dùng phục hồi từ **62,2 → 5,6 ms (-91%)**.
- **An toàn dịch vụ & thích ứng tráo vai:** Cấp 1 có hiệu lực trên switch sau **8,3–16,7 s**; **0 lần chặn nhầm (Drop = 0)** người dùng hợp lệ độc lập ở toàn bộ 7 cặp (và **0 lần can thiệp** trên Flash Crowd N04). Khi tráo vai nguồn tấn công sang `.11` (**A04-S2**, **A06-S2**), hệ thống giảm **94%–99%** Packet-In và tự động hạ bậc sau **52,2–74,7 s** khi tấn công dừng.

![Tổng hợp hiệu quả giảm thiểu trên các kịch bản](reports/figures/mit_summary.png)

![Diễn biến giảm thiểu TCP SYN Flood (A06-M3 vs A06-R1)](reports/figures/mit_A06-M3.png)

![Diễn biến giảm thiểu TCP SYN Flood tráo vai (A06-S2 vs A06-R4)](reports/figures/mit_A06-S2.png)
