
module core (                       //Don't modify interface
	input      		i_clk,
	input      		i_rst_n,
	input    	  	i_in_valid,
	input 	[31: 0] i_in_data,

	output			o_in_ready,

	output	[ 7: 0]	o_out_data1,
	output	[ 7: 0]	o_out_data2,
	output	[ 7: 0]	o_out_data3,
	output	[ 7: 0]	o_out_data4,

	output	[11: 0] o_out_addr1,
	output	[11: 0] o_out_addr2,
	output	[11: 0] o_out_addr3,
	output	[11: 0] o_out_addr4,

	output 			o_out_valid1,
	output 			o_out_valid2,
	output 			o_out_valid3,
	output 			o_out_valid4,

	output 			o_exe_finish
);

// ---------------------------------------------------------------------------
// Regs/Wires
// ---------------------------------------------------------------------------
localparam SRAM_NO 			= 8;
localparam BARCODE_START 	= 11'b11010011100;
localparam BARCODE_STOP 	= 13'b1100011101011;
localparam BARCODE_ONE  	= 11'b11001101100;
localparam BARCODE_TWO  	= 11'b11001100110;
localparam BARCODE_THREE 	= 11'b10010011000;
localparam BARCODE_FOUR     = 11'b10010001100;
localparam BARCODE_FIVE     = 11'b10001001100;
localparam BARCODE_HEIGHT 	= 10;

// FSM
reg [2:0] state, state_nxt;
localparam IDLE     	= 3'd0;
localparam LOAD_IMG 	= 3'd1;
localparam LOAD_DONE 	= 3'd2;
localparam LOAD_WEIGHTS = 3'd3;
localparam CONV			= 3'd4;
localparam CONV_DONE	= 3'd5;

// Input staging
reg  [31:0] in_data;
reg  [12:0] wr_idx, wr_idx_nxt;            // 0..4092 + 8 (global byte index)

// Barcode detection
reg [63 :0] fetch_row, fetch_row_nxt; // the fetching row
reg [63 :0] line_buffer 	[0:9]; 
reg [63 :0] line_buffer_nxt [0:9];
reg [5  :0] curr_col, curr_col_nxt; // barcode start column
reg [6  :0] fetched_row_cnt, fetched_row_cnt_nxt; // fetched row count

wire [3 :0] in_lsb;
wire barcode_match;
assign in_lsb = {in_data[24], in_data[16], in_data[8], in_data[0]}; // MSB, LSB

// Column-wise conditional vote across 10 rows:
// If bit in row0 is 1 -> AND rows 1..9; else -> OR rows 1..9
wire [63:0] rows_or;
wire [63:0] rows_and;
wire [63:0] col_vote;
wire [10:0] barcode_start_height; // height check
wire [12:0] barcode_stop_height;  // height check
wire [10:0] barcode_start;		  // pattern check
wire [12:0] barcode_stop;		  // pattern check
wire [1 :0] kernel_size, stride_size, dilation_size; 
wire height_match;
reg  [1 :0] kernel_size_r, stride_size_r, dilation_size_r;
reg  [1 :0] kernel_size_r_nxt, stride_size_r_nxt, dilation_size_r_nxt;

// Balanced trees to reduce wide-cone depth for OR/AND across 9 rows (0..8)
wire [63:0] rows_or_01  = line_buffer[0] | line_buffer[1];
wire [63:0] rows_or_23  = line_buffer[2] | line_buffer[3];
wire [63:0] rows_or_45  = line_buffer[4] | line_buffer[5];
wire [63:0] rows_or_67  = line_buffer[6] | line_buffer[7];
wire [63:0] rows_or_0123 = rows_or_01 | rows_or_23;
wire [63:0] rows_or_4567 = rows_or_45 | rows_or_67;
assign rows_or = rows_or_0123 | rows_or_4567 | line_buffer[8];

wire [63:0] rows_and_01  = line_buffer[0] & line_buffer[1];
wire [63:0] rows_and_23  = line_buffer[2] & line_buffer[3];
wire [63:0] rows_and_45  = line_buffer[4] & line_buffer[5];
wire [63:0] rows_and_67  = line_buffer[6] & line_buffer[7];
wire [63:0] rows_and_0123 = rows_and_01 & rows_and_23;
wire [63:0] rows_and_4567 = rows_and_45 & rows_and_67;
assign rows_and = rows_and_0123 & rows_and_4567 & line_buffer[8];
assign col_vote = 	(line_buffer[9] & rows_and) | (~line_buffer[9] & rows_or);

assign barcode_start_height = 	col_vote[(63 - curr_col) -: 11] ^ line_buffer[9][(63 - curr_col) -: 11];
assign barcode_stop_height = 	col_vote[(63 - (curr_col + 44)) -: 13] ^ line_buffer[9][(63 - (curr_col + 44)) -: 13];
assign height_match = 			~(|barcode_start_height) && ~(|barcode_stop_height);

// MSB-leftmost mapping: use reversed part-select; constrain curr_col to 0..7
assign barcode_start = line_buffer[9][(63 - curr_col) -: 11];
assign barcode_stop  = line_buffer[9][(63 - (curr_col + 44)) -: 13];
assign barcode_match = (barcode_start == BARCODE_START) && (barcode_stop == BARCODE_STOP) && (height_match);


// Debug: display barcode detection values
// always @(posedge i_clk) begin
// 	if (fetched_row_cnt >= BARCODE_HEIGHT && state == LOAD_IMG) begin
// 		if (barcode_match) begin
// 			$display("*** BARCODE MATCH FOUND at curr_col=%0d ***", curr_col);
// 			$display("row: %d, col: %d", fetched_row_cnt-10, curr_col);
// 		end
// 	end
// end

// if barcode match, register the correct kernel, stride, and dilation size
// Extract K/S/D 11b codes from the 33b data window (MSB-leftmost)
wire [10:0] codeK = line_buffer[9][(63 - (curr_col + 11)) -: 11];
wire [10:0] codeS = line_buffer[9][(63 - (curr_col + 22)) -: 11];
wire [10:0] codeD = line_buffer[9][(63 - (curr_col + 33)) -: 11];
assign kernel_size   = (codeK == BARCODE_THREE) ? 2'd3 : 2'd0;
assign stride_size   = (codeS == BARCODE_ONE)   ? 2'd1 : (codeS == BARCODE_TWO)   ? 2'd2 : 2'd0;
assign dilation_size = (codeD == BARCODE_ONE)   ? 2'd1 : (codeD == BARCODE_TWO)   ? 2'd2 : 2'd0;

wire valid; // valid configuration
assign valid = (|kernel_size_r) & (|stride_size_r) & (|dilation_size_r);

// output registers
reg			o_in_ready_r, o_in_ready_r_nxt;
reg [7	:0] o_out_data1_r, o_out_data2_r, o_out_data3_r, o_out_data4_r;
reg [7  :0] o_out_data1_r_nxt, o_out_data2_r_nxt, o_out_data3_r_nxt, o_out_data4_r_nxt;
reg [11	:0] o_out_addr1_r, o_out_addr2_r, o_out_addr3_r, o_out_addr4_r;
reg [11	:0] o_out_addr1_r_nxt, o_out_addr2_r_nxt, o_out_addr3_r_nxt, o_out_addr4_r_nxt;
reg 		o_out_valid1_r, o_out_valid2_r, o_out_valid3_r, o_out_valid4_r;
reg 		o_out_valid1_r_nxt, o_out_valid2_r_nxt, o_out_valid3_r_nxt, o_out_valid4_r_nxt;
reg 		o_exe_finish_r, o_exe_finish_r_nxt;

assign o_in_ready = o_in_ready_r;
assign o_out_data1 = o_out_data1_r;
assign o_out_data2 = o_out_data2_r;
assign o_out_data3 = o_out_data3_r;
assign o_out_data4 = o_out_data4_r;
assign o_out_addr1 = o_out_addr1_r;
assign o_out_addr2 = o_out_addr2_r;
assign o_out_addr3 = o_out_addr3_r;
assign o_out_addr4 = o_out_addr4_r;
assign o_out_valid1 = o_out_valid1_r;
assign o_out_valid2 = o_out_valid2_r;
assign o_out_valid3 = o_out_valid3_r;
assign o_out_valid4 = o_out_valid4_r;
assign o_exe_finish = o_exe_finish_r;

// weights
reg [1 :0] counter, counter_nxt; // can also be used for CONV
reg [7 :0] weights     [0 :8];
reg [7 :0] weights_nxt [0 :8];

// ---------------------------------------------------------------------------
// SRAM banks (8 × 512x8)
// ---------------------------------------------------------------------------

// Per-bank SRAM signals
wire [7:0] sram_q_w   [SRAM_NO-1:0];
reg  [7:0] sram_q_r   [SRAM_NO-1:0];
reg  [8:0] sram_a     [SRAM_NO-1:0];
reg  [8:0] sram_a_nxt [SRAM_NO-1:0];
reg  [7:0] sram_d     [SRAM_NO-1:0];
reg  [7:0] sram_d_nxt [SRAM_NO-1:0];
reg  [SRAM_NO-1:0] sram_wen, sram_wen_nxt; // active-low per bank
reg  sram_cen, sram_cen_nxt;

genvar gi;
generate
for (gi = 0; gi < SRAM_NO; gi = gi + 1) begin: SRAM_BANKS
	sram_512x8 u_sram (
		.Q  (sram_q_w[gi]),
		.CLK(i_clk),
		.CEN(sram_cen),
		.WEN(sram_wen[gi]),
		.A  (sram_a[gi]),
		.D  (sram_d[gi])
	);
end
endgenerate

wire is_stride2 = (stride_size_r == 2'd2);
wire is_dilation2 = (dilation_size_r == 2'd2);
wire [3:0] conv_mode; // [S2D2, S1D2, S2D1, S1D1]
assign conv_mode = (!is_stride2 & !is_dilation2) ? 4'b0001 :
			  ( is_stride2 & !is_dilation2) ? 4'b0010 :
			  (!is_stride2 &  is_dilation2) ? 4'b0100 :
			  ( is_stride2 &  is_dilation2) ? 4'b1000 :
			  4'b0000;
wire [3:0] pe_mode;
assign pe_mode = (!is_stride2) ? 4'b1111 :
				 (is_stride2) ? 4'b0101 :
				 4'b0000;

// ---------------------------------------------------------------------------
// LOADING PEs
// ---------------------------------------------------------------------------

wire [11:0] addr; // current computing pixel address
reg [11:0] wr_fetch, wr_fetch_nxt;
reg [11:0] wr_wait, wr_wait_nxt;
reg [11:0] wr_receive, wr_receive_nxt;
reg [11:0] wr_push, wr_push_nxt;
reg [11:0] wr_comp, wr_comp_nxt;

// pipeline registers
always @ (*) begin
	wr_fetch_nxt = wr_idx;
	wr_wait_nxt = wr_fetch;
	wr_receive_nxt = wr_wait;
	wr_push_nxt = wr_receive;
	wr_comp_nxt = wr_push;
end
always @ (posedge i_clk or negedge i_rst_n) begin
	if (!i_rst_n) begin
		wr_fetch <= 12'd0;
		wr_wait <= 12'd0;
		wr_receive <= 12'd0;
		wr_push <= 12'd0;
		wr_comp <= 12'd0;
	end else begin
		wr_fetch <= wr_fetch_nxt;
		wr_wait <= wr_wait_nxt;
		wr_receive <= wr_receive_nxt;
		wr_push <= wr_push_nxt;
		wr_comp <= wr_comp_nxt;
	end
end

// Window indices around wr_idx
wire [11:0] i_m2 = wr_idx - 12'd2;
wire [11:0] i_m1 = wr_idx - 12'd1;
wire [11:0] i0   = wr_idx + 12'd0;
wire [11:0] i1   = wr_idx + 12'd1;
wire [11:0] i2   = wr_idx + 12'd2;
wire [11:0] i3   = wr_idx + 12'd3;
wire [11:0] i4   = wr_idx + 12'd4;
wire [11:0] i5   = wr_idx + 12'd5;

// Bank/address mapping for the window, for fetching
wire [2:0] b_m2 = i_m2[2:0];
wire [2:0] b_m1 = i_m1[2:0];
wire [2:0] b0   = i0  [2:0];
wire [2:0] b1   = i1  [2:0];
wire [2:0] b2   = i2  [2:0];
wire [2:0] b3   = i3  [2:0];
wire [2:0] b4   = i4  [2:0];
wire [2:0] b5   = i5  [2:0];

wire [8:0] a_m2 = i_m2[11:3];
wire [8:0] a_m1 = i_m1[11:3];
wire [8:0] a0   = i0  [11:3];
wire [8:0] a1   = i1  [11:3];
wire [8:0] a2   = i2  [11:3];
wire [8:0] a3   = i3  [11:3];
wire [8:0] a4   = i4  [11:3];
wire [8:0] a5   = i5  [11:3];

// Registered SRAM read data
// for receiving
wire [11:0] i_m2_r = wr_receive - 12'd2;
wire [11:0] i_m1_r = wr_receive - 12'd1;
wire [11:0] i0_r   = wr_receive + 12'd0;
wire [11:0] i1_r   = wr_receive + 12'd1;
wire [11:0] i2_r   = wr_receive + 12'd2;
wire [11:0] i3_r   = wr_receive + 12'd3;
wire [11:0] i4_r   = wr_receive + 12'd4;
wire [11:0] i5_r   = wr_receive + 12'd5;

wire [2:0] b_m2_r = i_m2_r[2:0];
wire [2:0] b_m1_r = i_m1_r[2:0];
wire [2:0] b0_r   = i0_r[2:0];
wire [2:0] b1_r   = i1_r[2:0];
wire [2:0] b2_r   = i2_r[2:0];
wire [2:0] b3_r   = i3_r[2:0];
wire [2:0] b4_r   = i4_r[2:0];
wire [2:0] b5_r   = i5_r[2:0];

wire [7:0] r_m2 = sram_q_r[b_m2_r];
wire [7:0] r_m1 = sram_q_r[b_m1_r];
wire [7:0] r0   = sram_q_r[b0_r];
wire [7:0] r1   = sram_q_r[b1_r];
wire [7:0] r2   = sram_q_r[b2_r];
wire [7:0] r3   = sram_q_r[b3_r];
wire [7:0] r4   = sram_q_r[b4_r];
wire [7:0] r5   = sram_q_r[b5_r];

// Per-PE input triplets (MSB..LSB)
wire [23:0] pe_in [0:3];
assign pe_in[0] = (!is_dilation2) ? {r_m1, r0, r1} : {r_m2, r0, r2};
assign pe_in[1] = (!is_dilation2) ? {r0, r1, r2} : {r_m1, r1, r3};
assign pe_in[2] = (!is_dilation2) ? {r1, r2, r3} : {r0, r2, r4};
assign pe_in[3] = (!is_dilation2) ? {r2, r3, r4} : {r1, r3, r5};

reg pe_enable, pe_enable_nxt;

always @ (*) begin
	pe_enable_nxt = pe_enable;
	if (state == CONV & wr_idx[11:6] == 6'd2) begin
		pe_enable_nxt = 1'b1;
	end
end
always @ (posedge i_clk or negedge i_rst_n) begin
	if (!i_rst_n) begin
		pe_enable <= 1'b0;
	end else begin
		pe_enable <= pe_enable_nxt;
	end
end

wire [7 :0] pe_out [0 :3];
wire [11:0] pe_pixel [0:3];
wire [3:0] pe_out_valid;

assign addr = wr_comp;
assign pe_pixel[0] = addr;
assign pe_pixel[1] = addr + 12'd1;
assign pe_pixel[2] = addr + 12'd2;
assign pe_pixel[3] = addr + 12'd3;

genvar pi;
generate
for (pi = 0; pi < 4; pi = pi + 1) begin: PEs
	PE u_pe (
		.i_clk(i_clk),
		.i_rst_n(i_rst_n),
		.enable(pe_enable),
		.pe_mode(pe_mode[pi]),
		.conv_mode(conv_mode),
		.in_data(pe_in[pi]),
		.pixel(pe_pixel[pi]), // current computing pixel address
		.w0(weights[0]),
		.w1(weights[1]),
		.w2(weights[2]),
		.w3(weights[3]),
		.w4(weights[4]),
		.w5(weights[5]),
		.w6(weights[6]),
		.w7(weights[7]),
		.w8(weights[8]),
		.o_data(pe_out[pi]),
		.o_valid(pe_out_valid[pi])
	);
end
endgenerate


// ---------------------------------------------------------------------------
// FSM next-state
// ---------------------------------------------------------------------------
always @ (*) begin
	o_exe_finish_r_nxt = o_exe_finish_r;
	o_out_data1_r_nxt = o_out_data1_r;
	o_out_data2_r_nxt = o_out_data2_r;
	o_out_data3_r_nxt = o_out_data3_r;
	o_out_data4_r_nxt = o_out_data4_r;
	o_out_valid1_r_nxt = 1'b0;
	o_out_valid2_r_nxt = 1'b0;
	o_out_valid3_r_nxt = 1'b0;
	o_out_valid4_r_nxt = 1'b0;
	o_out_addr1_r_nxt = o_out_addr1_r;
	o_out_addr2_r_nxt = o_out_addr2_r;
	o_out_addr3_r_nxt = o_out_addr3_r;
	o_out_addr4_r_nxt = o_out_addr4_r;
	case (state)
		IDLE: begin
			if (i_in_valid) begin
				state_nxt = LOAD_IMG;
				o_in_ready_r_nxt = 1'b1;
			end else begin
				state_nxt = IDLE;
				o_in_ready_r_nxt = 1'b0;
			end
		end
		LOAD_IMG: begin
			if (wr_idx[12] & wr_idx[5]) begin // TODO: at 4100 (4092 + 8 * 4 + 4), extra cycle to register the codes if barcode detected at last row, last possible location (col = 7)
				state_nxt = LOAD_DONE;
				o_out_data1_r_nxt = (valid) ? kernel_size_r : 8'd0;
				o_out_data2_r_nxt = (valid) ? stride_size_r : 8'd0;
				o_out_data3_r_nxt = (valid) ? dilation_size_r : 8'd0;
				o_out_valid1_r_nxt = 1'b1;
				o_out_valid2_r_nxt = 1'b1;
				o_out_valid3_r_nxt = 1'b1;
			end else begin
				state_nxt = LOAD_IMG;
			end
			o_in_ready_r_nxt = 1'b1;

		end
		LOAD_DONE: begin
			state_nxt = (i_in_valid) ? LOAD_WEIGHTS : LOAD_DONE;
			o_in_ready_r_nxt = 1'b1;
			o_exe_finish_r_nxt = (valid) ? 1'b0 : 1'b1;
		end
		LOAD_WEIGHTS: begin
			state_nxt = (counter == 2'd2) ? CONV : LOAD_WEIGHTS;
			o_in_ready_r_nxt = (counter == 2'd2) ? 1'b0 : 1'b1;
		end
		CONV: begin
			o_in_ready_r_nxt = 1'b0;
			state_nxt = ((conv_mode[3]) & (addr == 12'd4028) | ((|conv_mode[2:0]) & (addr == 12'd4092))) ? CONV_DONE : CONV;
			o_out_valid1_r_nxt = pe_out_valid[0];
			o_out_valid2_r_nxt = pe_out_valid[1];
			o_out_valid3_r_nxt = pe_out_valid[2];
			o_out_valid4_r_nxt = pe_out_valid[3];
			o_out_data1_r_nxt = pe_out[0];
			o_out_data2_r_nxt = pe_out[1];
			o_out_data3_r_nxt = pe_out[2];
			o_out_data4_r_nxt = pe_out[3];
			o_out_addr1_r_nxt = (!is_stride2) ? addr : 
								(is_stride2) ? ((addr[11:7] << 5) + (addr[6:0] >> 1)): 0;
			o_out_addr2_r_nxt = addr + 12'd1;
			o_out_addr3_r_nxt = (!is_stride2) ? addr + 12'd2 : 
								(is_stride2) ? ((addr[11:7] << 5) + (addr[6:0] >> 1) + 12'd1) : 0;
			o_out_addr4_r_nxt = addr + 12'd3;
		end
		CONV_DONE: begin
			state_nxt = IDLE;
			o_in_ready_r_nxt = 1'b0;
			o_exe_finish_r_nxt = 1'b1;
		end
		default : begin
			state_nxt = IDLE;
			o_in_ready_r_nxt = 1'b0;
		end
	endcase
end

// ---------------------------------------------------------------------------
// LOADING WEIGHTS
// ---------------------------------------------------------------------------

integer k;
always @ (*) begin
	counter_nxt = counter;
	for (k = 0; k < 9; k = k + 1) begin
		weights_nxt[k] = weights[k];
	end
	if (state == LOAD_WEIGHTS) begin
		// Map MSB->LSB bytes to weights per input word (w1..w4, w5..w8, w9)
		case (counter)
			2'd0: begin
				weights_nxt[0] = in_data[31:24];
				weights_nxt[1] = in_data[23:16];
				weights_nxt[2] = in_data[15: 8];
				weights_nxt[3] = in_data[ 7: 0];
			end
			2'd1: begin
				weights_nxt[4] = in_data[31:24];
				weights_nxt[5] = in_data[23:16];
				weights_nxt[6] = in_data[15: 8];
				weights_nxt[7] = in_data[ 7: 0];
			end
			2'd2: begin
				weights_nxt[8] = in_data[31:24];
			end
			default: begin end
		endcase
		counter_nxt = counter + 1;
	end
end
// ---------------------------------------------------------------------------
// WRITING TO SRAM
// ---------------------------------------------------------------------------

// Precompute 4 target indices/banks/addresses for parallel write
wire [11:0] idx0 = wr_idx;
wire [11:0] idx1 = wr_idx + 12'd1;
wire [11:0] idx2 = wr_idx + 12'd2;
wire [11:0] idx3 = wr_idx + 12'd3;
wire [2	:0] bank0 = idx0[2:0];
wire [2	:0] bank1 = idx1[2:0];
wire [2	:0] bank2 = idx2[2:0];
wire [2	:0] bank3 = idx3[2:0];
wire [8	:0] addr0 = idx0[11:3];
wire [8	:0] addr1 = idx1[11:3];
wire [8	:0] addr2 = idx2[11:3];
wire [8	:0] addr3 = idx3[11:3];

integer bi;
always @ (*) begin
	// defaults
	wr_idx_nxt       = wr_idx;
	for (bi = 0; bi < SRAM_NO; bi = bi + 1) begin
		sram_a_nxt[bi]  = sram_a[bi];
		sram_d_nxt[bi]  = sram_d[bi];
	end
	sram_wen_nxt     = {SRAM_NO{1'b1}};
	sram_cen_nxt     = 1'b1;
	case (state)
		IDLE: begin
			wr_idx_nxt       = 12'd0;
		end
		LOAD_IMG: begin
			if (!wr_idx[12]) begin // wr_idx < 13'd4096
				// issue 4 bank writes in parallel
				sram_wen_nxt[bank0] = 1'b0; sram_a_nxt[bank0] = addr0; sram_d_nxt[bank0] = in_data[31:24];
				sram_wen_nxt[bank1] = 1'b0; sram_a_nxt[bank1] = addr1; sram_d_nxt[bank1] = in_data[23:16];
				sram_wen_nxt[bank2] = 1'b0; sram_a_nxt[bank2] = addr2; sram_d_nxt[bank2] = in_data[15: 8];
				sram_wen_nxt[bank3] = 1'b0; sram_a_nxt[bank3] = addr3; sram_d_nxt[bank3] = in_data[ 7: 0];
			end
			sram_cen_nxt = 1'b0;
			wr_idx_nxt = wr_idx + 12'd4;
		end
		CONV: begin
			// Issue read addresses for current window; data valid next cycle in sram_q_r
			sram_a_nxt[b_m2] = a_m2;
			sram_a_nxt[b_m1] = a_m1;
			sram_a_nxt[b0]   = a0;
			sram_a_nxt[b1]   = a1;
			sram_a_nxt[b2]   = a2;
			sram_a_nxt[b3]   = a3;
			sram_a_nxt[b4]   = a4;
			sram_a_nxt[b5]   = a5;
			// Advance wr_idx across the row segments/rows
			wr_idx_nxt = (!is_dilation2) ? ((&wr_idx[11:6]) ? (wr_idx[5:0]+12'd4) : wr_idx + 12'd64) : // 0, 64, ..., 4032, 4, 68, ..., 4036
						 (conv_mode[2]) ? ((&wr_idx[11:6]) ? (wr_idx[5:0] + 12'd4) : (&wr_idx[11:7]) ? (wr_idx[5:0] + 12'd64) : wr_idx + 12'd128) :
						 (conv_mode[3]) ? ((&wr_idx[11:7]) ? (wr_idx[5:0]+12'd4) : wr_idx + 12'd128) : 0;
			sram_cen_nxt = (wr_receive == 12'd4092) ? 1'b1 : sram_cen; // last data received from SRAM, turn off SRAM
		end
		default: begin
			wr_idx_nxt = 12'd0; // reset
			sram_cen_nxt = (state_nxt == CONV) ? 1'b0 : 1'b1;
		end
	endcase
end

// ---------------------------------------------------------------------------
// DECODING BARCODE
// ---------------------------------------------------------------------------

always @ (*) begin
	// defaults
	fetched_row_cnt_nxt = fetched_row_cnt;
	fetch_row_nxt = fetch_row;
	curr_col_nxt = curr_col;
	for (bi = 0; bi < 10; bi = bi + 1) begin
		line_buffer_nxt[bi] = line_buffer[bi];
	end

	case (state)
		IDLE: begin
			fetched_row_cnt_nxt = 6'd0;
			fetch_row_nxt = 64'd0;
			curr_col_nxt = 6'd0;
			for (bi = 0; bi < 10; bi = bi + 1) begin
				line_buffer_nxt[bi] = 64'd0;
			end
		end
		LOAD_IMG: begin
			fetch_row_nxt[(63 - wr_idx[5:0]) -: 4] = in_lsb; // positions 0,4,8,...,60
			// when the last segment (starting at bit 60) is written, the row is complete
			if (wr_idx[5:0] == 6'd60) begin
				// shift line buffer down and push completed row at index 0
				line_buffer_nxt[9] = line_buffer[8];
				line_buffer_nxt[8] = line_buffer[7];
				line_buffer_nxt[7] = line_buffer[6];
				line_buffer_nxt[6] = line_buffer[5];
				line_buffer_nxt[5] = line_buffer[4];
				line_buffer_nxt[4] = line_buffer[3];
				line_buffer_nxt[3] = line_buffer[2];
				line_buffer_nxt[2] = line_buffer[1];
				line_buffer_nxt[1] = line_buffer[0];
				line_buffer_nxt[0] = fetch_row_nxt;
				// clear for next row
				fetch_row_nxt = 64'd0;
				fetched_row_cnt_nxt = fetched_row_cnt + 6'd1;
			end
			if (fetched_row_cnt >= BARCODE_HEIGHT) begin // start checking for barcode
				// advance only on row completion, wrap 0..7
				if (wr_idx[5:0] == 6'd60) curr_col_nxt = 6'd0;
				else if (curr_col == 6'd7) curr_col_nxt = curr_col;
				else curr_col_nxt = curr_col + 6'd1;
			end
		end
		default: begin
			// keep
		end
	endcase
end


// ---------------------------------------------------------------------------
// Sequential regs
// ---------------------------------------------------------------------------
always @ (posedge i_clk or negedge i_rst_n) begin
	if (!i_rst_n) begin
		state        	<= IDLE;
		in_data      	<= 32'd0;
		wr_idx       	<= 12'd0;
		sram_wen     	<= {SRAM_NO{1'b1}};
		sram_cen     	<= 1'b1;
		for (bi = 0; bi < SRAM_NO; bi = bi + 1) begin
			sram_a [bi]  <= 9'd0;
			sram_d [bi]  <= 8'd0;
			sram_q_r[bi] <= 8'd0;
		end
		// barcode buffers
		fetch_row     <= 64'd0;
		for (bi = 0; bi < 10; bi = bi + 1) begin
			line_buffer[bi] <= 64'd0;
		end
		for (bi = 0; bi < 9; bi = bi + 1) begin
			weights[bi] <= 8'd0;
		end
		curr_col 		<= 6'd0;
		fetched_row_cnt <= 6'd0;
		counter 		<= 2'd0;
	end else begin
		state        	<= state_nxt;
		in_data      	<= (i_in_valid) ? i_in_data : 0;
		wr_idx       	<= wr_idx_nxt;
		sram_wen     	<= sram_wen_nxt;
		sram_cen     	<= sram_cen_nxt;
		for (bi = 0; bi < SRAM_NO; bi = bi + 1) begin
			sram_a [bi]  <= sram_a_nxt[bi];
			sram_d [bi]  <= sram_d_nxt[bi];
			sram_q_r[bi] <= sram_q_w[bi];
		end
		// barcode buffers
		fetch_row <= fetch_row_nxt;
		for (bi = 0; bi < 10; bi = bi + 1) begin
			line_buffer[bi] <= line_buffer_nxt[bi];
		end
		for (bi = 0; bi < 9; bi = bi + 1) begin
			weights[bi] <= weights_nxt[bi];
		end
		curr_col 		<= curr_col_nxt;
		fetched_row_cnt <= fetched_row_cnt_nxt;
		counter 		<= counter_nxt;
	end
end

// register the kernel, stride, and dilation size
always @ (*) begin
	kernel_size_r_nxt = kernel_size_r;
	stride_size_r_nxt = stride_size_r;
	dilation_size_r_nxt = dilation_size_r;
	if (state == LOAD_IMG && barcode_match) begin
		kernel_size_r_nxt = kernel_size;
		stride_size_r_nxt = stride_size;
		dilation_size_r_nxt = dilation_size;
	end
end


always @ (posedge i_clk or negedge i_rst_n) begin
	if (!i_rst_n) begin
		kernel_size_r <= 2'd0;
		stride_size_r <= 2'd0;
		dilation_size_r <= 2'd0;
		o_in_ready_r <= 1'b0;
		o_out_data1_r <= 8'd0;
		o_out_data2_r <= 8'd0;
		o_out_data3_r <= 8'd0;
		o_out_data4_r <= 8'd0;
		o_out_addr1_r <= 12'd0;
		o_out_addr2_r <= 12'd0;
		o_out_addr3_r <= 12'd0;
		o_out_addr4_r <= 12'd0;
		o_out_valid1_r <= 1'b0;
		o_out_valid2_r <= 1'b0;
		o_out_valid3_r <= 1'b0;
		o_out_valid4_r <= 1'b0;
		o_exe_finish_r <= 1'b0;
	end else begin
		o_in_ready_r <= o_in_ready_r_nxt;
		o_out_data1_r <= o_out_data1_r_nxt;
		o_out_data2_r <= o_out_data2_r_nxt;
		o_out_data3_r <= o_out_data3_r_nxt;
		o_out_valid1_r <= o_out_valid1_r_nxt;
		o_out_valid2_r <= o_out_valid2_r_nxt;
		o_out_valid3_r <= o_out_valid3_r_nxt;
		o_out_data4_r <= o_out_data4_r_nxt;
		o_out_valid4_r <= o_out_valid4_r_nxt;
		o_out_addr1_r <= o_out_addr1_r_nxt;
		o_out_addr2_r <= o_out_addr2_r_nxt;
		o_out_addr3_r <= o_out_addr3_r_nxt;
		o_out_addr4_r <= o_out_addr4_r_nxt;
		o_exe_finish_r <= o_exe_finish_r_nxt;
		kernel_size_r <= kernel_size_r_nxt;
		stride_size_r <= stride_size_r_nxt;
		dilation_size_r <= dilation_size_r_nxt;
	end
end

endmodule

module PE (
	input i_clk,
	input i_rst_n,
	input enable,
	input pe_mode,
	input [3:0] conv_mode,
	input [23:0] in_data,
	input [11:0] pixel, // current computing pixel address
	input [7 :0] w0,
	input [7 :0] w1,
	input [7 :0] w2,
	input [7 :0] w3,
	input [7 :0] w4,
	input [7 :0] w5,
	input [7 :0] w6,
	input [7 :0] w7,
	input [7 :0] w8,
	output [7:0] o_data,
	output       o_valid
);

reg [1 :0] counter, counter_nxt;
reg skip, skip_nxt; // for stride 2

reg [7 :0] d0, d0_nxt, d1, d1_nxt, d2, d2_nxt;
reg [7 :0] d3, d3_nxt, d4, d4_nxt, d5, d5_nxt;
reg [7 :0] d6, d6_nxt, d7, d7_nxt, d8, d8_nxt;

wire signed [15:0] p0, p1, p2, p3, p4, p5, p6, p7, p8;
wire signed [19:0] acc_row_0, acc_row_1, acc_row_2, acc;
wire signed [19:0] bias;
wire signed [19:0] acc_rounded;
wire signed [12:0] int_s13;
wire signed round;
wire [7:0] int_clamped;
wire bottom_padding, right_padding, left_padding, top_padding;

assign p0 = $signed(w0) * $signed({1'b0,d0});
assign p1 = $signed(w1) * $signed({1'b0,d1});
assign p2 = $signed(w2) * $signed({1'b0,d2});
assign p3 = $signed(w3) * $signed({1'b0,d3});
assign p4 = $signed(w4) * $signed({1'b0,d4});
assign p5 = $signed(w5) * $signed({1'b0,d5});
assign p6 = $signed(w6) * $signed({1'b0,d6});
assign p7 = $signed(w7) * $signed({1'b0,d7});
assign p8 = $signed(w8) * $signed({1'b0,d8});

// Balanced adder tree with masked products to reduce fan-in and depth
wire signed [19:0] pp0 = {{4{p0[15]}},p0};
wire signed [19:0] pp1 = {{4{p1[15]}},p1};
wire signed [19:0] pp2 = {{4{p2[15]}},p2};
wire signed [19:0] pp3 = {{4{p3[15]}},p3};
wire signed [19:0] pp4 = {{4{p4[15]}},p4};
wire signed [19:0] pp5 = {{4{p5[15]}},p5};
wire signed [19:0] pp6 = {{4{p6[15]}},p6};
wire signed [19:0] pp7 = {{4{p7[15]}},p7};
wire signed [19:0] pp8 = {{4{p8[15]}},p8};

// Select masks per padding case for each row
wire use0_l = ~left_padding;  // use left pixel when not left padding
wire use2_r = ~right_padding; // use right pixel when not right padding

// Row0: choose two or three terms
wire signed [19:0] row0_a = use0_l ? pp0 : 20'sd0;
wire signed [19:0] row0_b = pp1; // always used
wire signed [19:0] row0_c = use2_r ? pp2 : 20'sd0;
wire signed [19:0] row0_ab = row0_a + row0_b;
assign acc_row_0 = row0_ab + row0_c;

// Row1
wire signed [19:0] row1_a = use0_l ? pp3 : 20'sd0;
wire signed [19:0] row1_b = pp4;
wire signed [19:0] row1_c = use2_r ? pp5 : 20'sd0;
wire signed [19:0] row1_ab = row1_a + row1_b;
assign acc_row_1 = row1_ab + row1_c;

// Row2
wire signed [19:0] row2_a = use0_l ? pp6 : 20'sd0;
wire signed [19:0] row2_b = pp7;
wire signed [19:0] row2_c = use2_r ? pp8 : 20'sd0;
wire signed [19:0] row2_ab = row2_a + row2_b;
assign acc_row_2 = row2_ab + row2_c;

// Accumulator with guard bits: 16 + ceil(log2(9)) = 20 bits, still Q7
wire signed [19:0] sum01 = acc_row_0 + acc_row_1;
assign acc = (bottom_padding) ? sum01 :
			 (top_padding) ? (acc_row_1 + acc_row_2) :
							(sum01 + acc_row_2);

// Round to nearest with ties to positive infinity: add 0.5, then shift
wire signed [19:0] acc_bias = acc + 20'sd64;
assign int_s13 = acc_bias >>> 7;
assign int_clamped = int_s13[12] ? 8'd0 :
						(int_s13 > 13'sd255 ? 8'd255 : int_s13[7:0]);
assign o_data = int_clamped;

assign o_valid = (conv_mode[0] | conv_mode[2] | conv_mode[3]) ? ((counter == 2'd2) & pe_mode): // stride = 1 + mode_s2d2
				(conv_mode[1]) ? ((counter == 2'd2) & pe_mode & skip) : 0; // mode_s2d1

assign top_padding = (|conv_mode[1:0]) ? (pixel[11:6] == 6'd0) : // dilation = 1
					((pixel[11:6] == 6'd0) | (pixel[11:6] == 6'd1)); // dilation = 2
assign bottom_padding = (|conv_mode[1:0]) ? (&pixel[11:6]) : 
					(&pixel[11:7]);
assign left_padding = (|conv_mode[1:0]) ? (pixel[5:0] == 6'd0) : 
					((pixel[5:0] == 6'd0) | (pixel[5:0] == 6'd1));
assign right_padding = (|conv_mode[1:0]) ? (pixel[5:0] == 6'd63) : 
				   ((pixel[5:0] == 6'd63) | (pixel[5:0] == 6'd62));

always @ (*) begin
	if (enable) begin
		d0_nxt = d3;
		d1_nxt = d4;
		d2_nxt = d5;
		d3_nxt = d6;
		d4_nxt = d7;
		d5_nxt = d8;
		d6_nxt = in_data[23:16];
		d7_nxt = in_data[15: 8];
		d8_nxt = in_data[ 7: 0];
		counter_nxt = (counter == 2'd2) ? counter : counter + 2'd1;
	end else begin
		d0_nxt = d0;
		d1_nxt = d1;
		d2_nxt = d2;
		d3_nxt = d3;
		d4_nxt = d4;
		d5_nxt = d5;
		d6_nxt = d6;
		d7_nxt = d7;
		d8_nxt = d8;
		counter_nxt = 2'd0;
	end
	skip_nxt = (counter == 2'd2) ? ~skip : skip;
end

always @ (posedge i_clk or negedge i_rst_n) begin
	if (!i_rst_n) begin
		d0 <= 8'd0;
		d1 <= 8'd0;
		d2 <= 8'd0;
		d3 <= 8'd0;
		d4 <= 8'd0;
		d5 <= 8'd0;
		d6 <= 8'd0;
		d7 <= 8'd0;
		d8 <= 8'd0;
		counter <= 2'd0;
		skip <= 1'b1;
	end else begin
		d0 <= d0_nxt;
		d1 <= d1_nxt;
		d2 <= d2_nxt;
		d3 <= d3_nxt;
		d4 <= d4_nxt;
		d5 <= d5_nxt;
		d6 <= d6_nxt;
		d7 <= d7_nxt;
		d8 <= d8_nxt;
		counter <= counter_nxt;
		skip <= skip_nxt;
	end
end

endmodule
