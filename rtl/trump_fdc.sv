module trump_fdc #(
	parameter CLK_MHZ = 84,
	parameter WIDE    = 0
)(
	input             clk,
	input             reset,

	input             sel_fdc,
	input             sel_ctl,
	input             rd_stb,
	input             wr_stb,
	input             a1,
	input             uds,
	input             lds,
	input      [15:0] din,
	output reg [15:0] dout,

	input       [2:0] img_mounted,
	input      [63:0] img_size,
	input       [2:0] wprot,

	output reg [31:0] sd_lba,
	output reg  [2:0] sd_rd = 3'd0,
	output reg  [2:0] sd_wr = 3'd0,
	input             sd_ack,
	input  [8-WIDE:0] sd_buff_addr,
	input  [7+8*WIDE:0] sd_buff_dout,
	output [7+8*WIDE:0] sd_buff_din,
	input             sd_buff_wr,

	output            led
);

localparam SPT       = 9;
localparam TRK_BYTES = 6250;
localparam ID1_START = 75;
localparam SEC_BYTES = 658;
localparam ID_LEN    = 7;
localparam DATA_GAP  = 39;
localparam MAXCYL    = 84;

reg [6:0] us_div = 7'd0;
reg       tick_us;
always @(posedge clk) begin
	tick_us <= (us_div == CLK_MHZ - 1);
	us_div  <= (us_div == CLK_MHZ - 1) ? 7'd0 : us_div + 7'd1;
end

reg  [5:0] ctl = 6'd0;
wire [1:0] drv     = ctl[1] ? 2'd0 : ctl[0] ? 2'd1 : ctl[4] ? 2'd2 : 2'd3;
wire       drv_def = (drv != 2'd3);
wire       side    = ctl[3];

reg  [3:0] present = 4'd0;
reg  [6:0] ncyl[0:3];
reg  [6:0] head[0:3];
wire [6:0] cyl     = head[drv];
wire       disk    = present[drv];
wire [3:0] wprot4  = {1'b0, wprot};
wire       disk_wp = disk && wprot4[drv];
wire       turning = ctl[2] && disk;
wire       on_disk = disk && (cyl < ncyl[drv]);
wire       tr00    = drv_def && (cyl == 7'd0);

integer i;
initial for (i = 0; i < 4; i = i + 1) begin ncyl[i] = 7'd0; head[i] = 7'd0; end

reg  [2:0] mnt_d = 3'd0;
reg        mnt_run = 1'b0;
reg  [1:0] mnt_drv;
reg [22:0] mnt_left;
reg  [6:0] mnt_cyl;
wire [2:0] mnt_new = img_mounted & ~mnt_d;
always @(posedge clk) begin
	mnt_d <= img_mounted;
	if (|mnt_new) begin
		mnt_drv  <= mnt_new[0] ? 2'd0 : mnt_new[1] ? 2'd1 : 2'd2;
		mnt_left <= (|img_size[63:32]) ? 23'h7fffff : img_size[31:9];
		mnt_cyl  <= 7'd0;
		mnt_run  <= 1'b1;
		if (mnt_new[0]) present[0] <= 1'b0;
		if (mnt_new[1]) present[1] <= 1'b0;
		if (mnt_new[2]) present[2] <= 1'b0;
	end else if (mnt_run) begin
		if (mnt_left >= 23'd18 && mnt_cyl != 7'd100) begin
			mnt_left <= mnt_left - 23'd18;
			mnt_cyl  <= mnt_cyl + 7'd1;
		end else begin
			mnt_run <= 1'b0;
			ncyl[mnt_drv]    <= mnt_cyl;
			present[mnt_drv] <= (mnt_cyl != 7'd0) && (mnt_cyl <= MAXCYL);
		end
	end
end

reg  [4:0] us32  = 5'd0;
reg [12:0] rpos  = 13'd0;
reg  [3:0] sect  = 4'd0;
reg  [9:0] spos  = 10'd0;
reg        tick_b, idx, id_end;
always @(posedge clk) begin
	tick_b <= 1'b0;
	idx    <= 1'b0;
	id_end <= 1'b0;
	if (tick_us && ctl[2]) begin
		us32 <= us32 + 5'd1;
		if (&us32) begin
			tick_b <= 1'b1;
			if (rpos == TRK_BYTES - 1) begin
				rpos <= 13'd0;
				sect <= 4'd0;
				spos <= 10'd0;
				idx  <= turning;
			end else begin
				rpos <= rpos + 13'd1;
				spos <= spos + 10'd1;
				if (sect == 4'd0 ? (spos == ID1_START - 1) : (sect <= SPT && spos == SEC_BYTES - 1)) begin
					spos <= 10'd0;
					sect <= sect + 4'd1;
				end
				if (sect != 4'd0 && sect <= SPT && spos == ID_LEN - 1) id_end <= turning;
			end
		end
	end
end
wire index = turning && (rpos < 13'd62);

reg  [3:0] io_sec = 4'd1;
reg        io_rd  = 1'b0;
wire [3:0] io_s0 = io_sec - 4'd1;
reg [12:0] fa;
reg  [7:0] fd;
wire [7:0] fq;
reg        fwe;
trump_trkbuf #(.WIDE(WIDE)) trkbuf(
	.clk ( clk ),
	.a_a ( {io_s0, sd_buff_addr} ), .d_a ( sd_buff_dout ),
	.we_a( sd_buff_wr && sd_ack && io_rd ), .q_a ( sd_buff_din ),
	.a_b ( fa ), .d_b ( fd ), .we_b( fwe ), .q_b ( fq )
);

localparam [4:0]
	S_IDLE = 5'd0,  S_SPIN  = 5'd1,  S_SETTLE = 5'd2,  S_START = 5'd3,
	S_T1   = 5'd4,  S_T1DLY = 5'd5,  S_T1END  = 5'd6,  S_T1VS  = 5'd7,  S_T1V = 5'd8,
	S_FIND = 5'd9,  S_RGAP  = 5'd10, S_RDATA  = 5'd11, S_WDATA = 5'd12, S_TAIL = 5'd13,
	S_RADR = 5'd14, S_RACRC = 5'd15, S_RADATA = 5'd16,
	S_WT0  = 5'd17, S_WTIDX = 5'd18, S_WT     = 5'd19, S_DONE  = 5'd20;

reg  [4:0] st = S_IDLE;
reg  [7:0] cmd = 8'd0, trk = 8'd0, sec = 8'd1, data = 8'd0;
reg        busy = 1'b0, drq = 1'b0, type1 = 1'b1;
reg        rnf = 1'b0, lost = 1'b0, wp = 1'b0, mo = 1'b0, s5 = 1'b0;
reg [13:0] dly = 14'd0;
reg  [2:0] idxn;
reg  [2:0] revs;
reg  [3:0] idle_cnt;
reg  [7:0] steps;
reg        dir_in = 1'b0;
reg  [9:0] ptr;
reg  [5:0] gap;
reg [31:0] ra_id;
reg [31:0] ra_sh;
reg [15:0] crc;
reg  [5:0] crc_n;

reg        wt_v;
reg        wt_skip;
reg [12:0] wt_n;
reg [11:0] wt_stall;
reg  [1:0] wt_a1;
reg  [2:0] wt_id;
reg        wt_dam;
reg        wt_data;
reg  [7:0] wt_sec, wt_len;

reg  [1:0] tag_drv = 2'd3;
reg  [6:0] tag_cyl = 7'd0;
reg        tag_side = 1'b0;
reg  [9:1] valid = 9'd0, dirty = 9'd0;
reg        io_busy = 1'b0;
wire       tag_ok  = (tag_drv == drv) && (tag_cyl == cyl) && (tag_side == side);
wire       sec_ok  = (sec >= 8'd1) && (sec <= SPT);
wire       match   = on_disk && sec_ok && (trk == {1'b0, cyl});
wire       is_wr   = cmd[5];
wire       buf_ok  = tag_ok && (is_wr ? !(io_busy && io_rd && io_sec == sec[3:0]) : valid[sec[3:0]]);
reg  [9:1] done_set;

wire       hold    = (st >= S_RGAP && st <= S_TAIL) || st == S_WT;
wire       seeking = (st >= S_T1 && st <= S_T1VS);

wire [7:0] status = type1 ?
	{mo, disk_wp, s5 && mo, rnf, 1'b0, tr00, index, busy} :
	{mo, wp, 1'b0, rnf, 1'b0, lost, drq, busy};

wire [13:0] rate = (cmd[1:0] == 2'd0) ? 14'd6000 : (cmd[1:0] == 2'd1) ? 14'd12000 :
                   (cmd[1:0] == 2'd2) ? 14'd2000 : 14'd3000;

wire       wr_cmd  = sel_fdc && wr_stb && !a1 && uds;
wire       wr_trk  = sel_fdc && wr_stb && !a1 && lds;
wire       wr_sec  = sel_fdc && wr_stb &&  a1 && uds;
wire       wr_data = sel_fdc && wr_stb &&  a1 && lds;
wire       rd_data = sel_fdc && rd_stb &&  a1 && lds;

function [15:0] crc_bit(input [15:0] c, input b);
	crc_bit = (c[15] ^ b) ? ({c[14:0], 1'b0} ^ 16'h1021) : {c[14:0], 1'b0};
endfunction

reg        step_in_now, t1_stop;
always @(*) begin
	step_in_now = dir_in;
	t1_stop     = 1'b0;
	casez (cmd[6:4])
	3'b000: begin step_in_now = 1'b0; t1_stop = tr00 || (steps == 8'd255); end
	3'b001: begin
		step_in_now = (data > trk);
		t1_stop     = (trk == data) || (!step_in_now && tr00);
	end
	3'b01?: t1_stop = (steps != 8'd0);
	3'b10?: begin step_in_now = 1'b1; t1_stop = (steps != 8'd0); end
	3'b11?: begin step_in_now = 1'b0; t1_stop = (steps != 8'd0); end
	endcase
end

always @(posedge clk) begin
	if (fwe) ptr <= ptr + 10'd1;
	fwe      <= 1'b0;
	done_set <= 9'd0;
	if (tick_us && dly != 14'd0) dly <= dly - 14'd1;

	if (sel_ctl && wr_stb && uds) ctl <= din[13:8];
	if (rd_stb) begin
		if (sel_fdc) dout <= a1 ? {sec, data} : {status, trk};
		else         dout <= 16'hffff;
	end
	if (wr_trk && !busy) trk  <= din[7:0];
	if (wr_sec && !busy) sec  <= din[15:8];
	if (wr_data)         data <= din[7:0];

	case (st)
	S_IDLE: if (idx && mo) begin
		idle_cnt <= idle_cnt + 4'd1;
		if (idle_cnt == 4'd8) begin mo <= 1'b0; s5 <= 1'b0; end
	end

	S_SPIN:
		if (idxn != 3'd0) begin
			if (idx) begin
				idxn <= idxn - 3'd1;
				if (idxn == 3'd1) s5 <= 1'b1;
			end
		end else if (cmd[7] && cmd[2]) begin
			dly <= 14'd15000;
			st  <= S_SETTLE;
		end else st <= S_START;

	S_SETTLE: if (dly == 14'd0) st <= S_START;

	S_START: begin
		steps <= 8'd0;
		revs  <= 3'd0;
		ptr   <= 10'd0;
		if (!cmd[7]) begin
			if (cmd[6:4] == 3'b000) begin trk <= 8'hff; data <= 8'd0; end
			st <= S_T1;
		end else if (!cmd[6] || cmd[5:4] == 2'b11) begin
			if ((cmd[6] || is_wr) && disk_wp) begin
				wp <= 1'b1;
				st <= S_DONE;
			end else if (cmd[6]) begin
				drq  <= 1'b1;
				wt_v <= 1'b0;
				st   <= S_WT0;
			end else st <= S_FIND;
		end else st <= (cmd[5:4] == 2'b00) ? S_RADR : S_DONE;
	end

	S_T1: begin
		if (!t1_stop) begin
			dir_in <= step_in_now;
			if (drv_def) begin
				if (step_in_now) begin
					if (cyl < MAXCYL - 1) head[drv] <= cyl + 7'd1;
				end else if (cyl != 7'd0) head[drv] <= cyl - 7'd1;
			end
			if (cmd[6:5] == 2'b00 || cmd[4]) trk <= step_in_now ? trk + 8'd1 : trk - 8'd1;
			steps <= steps + 8'd1;
			dly   <= rate;
			st    <= S_T1DLY;
		end else begin
			st <= S_T1END;
			if (cmd[6:4] == 3'b000 && !tr00) begin rnf <= 1'b1; st <= S_DONE; end
			else if (cmd[6:5] == 2'b00 && tr00 && (cmd[4] ? trk != data : 1'b1)) trk <= 8'd0;
		end
	end
	S_T1DLY: if (dly == 14'd0) st <= S_T1;
	S_T1END: if (cmd[2]) begin dly <= 14'd15000; st <= S_T1VS; end else st <= S_DONE;
	S_T1VS:  if (dly == 14'd0) st <= S_T1V;
	S_T1V: begin
		if (id_end && on_disk && trk == {1'b0, cyl}) st <= S_DONE;
		if (idx) begin
			revs <= revs + 3'd1;
			if (revs == 3'd5) begin rnf <= 1'b1; st <= S_DONE; end
		end
	end

	S_FIND: begin
		if (idx) begin
			revs <= revs + 3'd1;
			if (match && !buf_ok) revs <= 3'd0;
			else if (revs == 3'd5) begin rnf <= 1'b1; st <= S_DONE; end
		end
		if (id_end && match && buf_ok && sect == sec[3:0]) begin
			ptr <= 10'd0;
			gap <= DATA_GAP - 1;
			if (is_wr) begin drq <= 1'b1; st <= S_WDATA; end
			else st <= S_RGAP;
		end
	end
	S_RGAP: if (tick_b) begin
		gap <= gap - 6'd1;
		if (gap == 6'd0) st <= S_RDATA;
	end
	S_RDATA: begin
		if (tick_b && !drq) begin
			if (!ptr[9]) begin
				data <= fq;
				drq  <= 1'b1;
				ptr  <= ptr + 10'd1;
			end else begin
				gap <= 6'd2;
				st  <= S_TAIL;
			end
		end
	end
	S_WDATA: begin
		if (ptr[9]) begin
			done_set[sec[3:0]] <= 1'b1;
			gap <= 6'd4;
			st  <= S_TAIL;
		end else if (tick_b && !drq && !fwe) drq <= 1'b1;
		if (wr_data && drq) begin
			fwe <= 1'b1;
			fd  <= din[7:0];
			drq <= 1'b0;
		end
	end
	S_TAIL: if (tick_b) begin
		gap <= gap - 6'd1;
		if (gap == 6'd0) begin
			revs <= 3'd0;
			if (cmd[4]) begin sec <= sec + 8'd1; st <= S_FIND; end
			else st <= S_DONE;
		end
	end

	S_RADR: begin
		if (idx) begin
			revs <= revs + 3'd1;
			if (revs == 3'd5) begin rnf <= 1'b1; st <= S_DONE; end
		end
		if (id_end && on_disk) begin
			ra_id <= {1'b0, cyl, 7'd0, side, 4'd0, sect, 8'd2};
			ra_sh <= {1'b0, cyl, 7'd0, side, 4'd0, sect, 8'd2};
			crc   <= 16'hB230;
			crc_n <= 6'd32;
			sec   <= {1'b0, cyl};
			st    <= S_RACRC;
		end
	end
	S_RACRC:
		if (crc_n != 6'd0) begin
			crc   <= crc_bit(crc, ra_sh[31]);
			ra_sh <= {ra_sh[30:0], 1'b0};
			crc_n <= crc_n - 6'd1;
		end else begin
			ptr <= 10'd0;
			st  <= S_RADATA;
		end
	S_RADATA: if (tick_b && !drq) begin
		if (ptr != 10'd6) begin
			drq <= 1'b1;
			ptr <= ptr + 10'd1;
			case (ptr[2:0])
				3'd0: data <= ra_id[31:24];
				3'd1: data <= ra_id[23:16];
				3'd2: data <= ra_id[15:8];
				3'd3: data <= ra_id[7:0];
				3'd4: data <= crc[15:8];
				default: data <= crc[7:0];
			endcase
		end else st <= S_DONE;
	end

	S_WT0: if (wr_data) begin drq <= 1'b0; wt_v <= 1'b1; st <= S_WTIDX; end
	S_WTIDX: if (idx && on_disk && tag_ok && !(io_busy && io_rd)) begin
		wt_n     <= 13'd0;
		wt_stall <= 12'd0;
		wt_a1    <= 2'd0;
		wt_id    <= 3'd0;
		wt_dam   <= 1'b0;
		wt_data  <= 1'b0;
		wt_skip  <= 1'b0;
		st       <= S_WT;
	end else if (idx && !on_disk) begin
		rnf <= 1'b1;
		st  <= S_DONE;
	end
	S_WT: begin
		if (wr_data && drq) begin drq <= 1'b0; wt_v <= 1'b1; end
		if (wt_n == TRK_BYTES) st <= S_DONE;
		else if (tick_b) begin
			if (wt_skip) begin
				wt_skip <= 1'b0;
				wt_n    <= wt_n + 13'd1;
			end else if (wt_v) begin
				wt_n     <= wt_n + 13'd1;
				wt_stall <= 12'd0;
				wt_v     <= 1'b0;
				drq      <= 1'b1;
				wt_a1    <= (data == 8'hF5 || data == 8'hA1) ? ((&wt_a1) ? wt_a1 : wt_a1 + 2'd1) : 2'd0;
				if (wt_data) begin
					fwe <= 1'b1;
					fd  <= data;
					if (ptr == 10'd511) begin
						wt_data <= 1'b0;
						done_set[wt_sec[3:0]] <= 1'b1;
					end
				end else begin
					if (data == 8'hF7) wt_skip <= 1'b1;
					if (wt_id != 3'd0) begin
						wt_id <= wt_id - 3'd1;
						if (wt_id == 3'd2) wt_sec <= data;
						if (wt_id == 3'd1) begin wt_len <= data; wt_dam <= 1'b1; end
					end else if ((&wt_a1) && data == 8'hFE) begin
						wt_id  <= 3'd4;
						wt_dam <= 1'b0;
					end else if ((&wt_a1) && (data == 8'hFB || data == 8'hF8) && wt_dam) begin
						wt_dam <= 1'b0;
						ptr    <= 10'd0;
						wt_data <= (wt_len == 8'd2) && (wt_sec >= 8'd1) && (wt_sec <= SPT);
					end
				end
			end else begin
				wt_stall <= wt_stall + 12'd1;
				if (wt_stall == 12'd1600) begin lost <= 1'b1; st <= S_DONE; end
			end
		end
	end

	S_DONE: begin
		busy     <= 1'b0;
		drq      <= 1'b0;
		idle_cnt <= 4'd0;
		st       <= S_IDLE;
	end
	default: st <= S_IDLE;
	endcase

	if (rd_data && !(st == S_WT0 || st == S_WT || st == S_WDATA)) drq <= 1'b0;

	if (wr_cmd) begin
		if (din[15:12] == 4'hD) begin
			busy     <= 1'b0;
			drq      <= 1'b0;
			type1    <= 1'b1;
			mo       <= 1'b1;
			s5       <= 1'b1;
			idle_cnt <= 4'd0;
			st       <= S_IDLE;
		end else if (!busy) begin
			cmd   <= din[15:8];
			busy  <= 1'b1;
			drq   <= 1'b0;
			type1 <= !din[15];
			rnf   <= 1'b0;
			lost  <= 1'b0;
			wp    <= 1'b0;
			mo    <= 1'b1;
			idxn  <= (!din[11] && !mo) ? 3'd6 : 3'd0;
			s5    <= din[11] || mo;
			st    <= S_SPIN;
		end
	end

	if (reset) begin
		st    <= S_IDLE;
		ctl   <= 6'd0;
		busy  <= 1'b0;
		drq   <= 1'b0;
		type1 <= 1'b1;
		mo    <= 1'b0;
		s5    <= 1'b0;
		rnf   <= 1'b0;
		lost  <= 1'b0;
		wp    <= 1'b0;
		sec   <= 8'd1;
		trk   <= 8'd0;
	end
end

wire [3:0] f_sec = (st == S_WT) ? wt_sec[3:0] : sec[3:0];
wire [3:0] f_s0  = f_sec - 4'd1;
always @(*) fa = {f_s0, ptr[8:0]};

localparam [1:0] IO_IDLE = 2'd0, IO_REQ = 2'd1, IO_XFER = 2'd2;
reg  [1:0] io_st = IO_IDLE;
reg  [3:0] nxt = 4'd1;
reg        ack_d = 1'b0;
wire [7:0] ts = {tag_cyl, tag_side};
wire [2:0] tag_1h = (tag_drv == 2'd3) ? 3'd0 : (3'd1 << tag_drv);
wire       wr_here = is_wr && (st == S_FIND || st == S_WDATA || st == S_TAIL);
wire       want = (st == S_FIND) && match && !is_wr && !valid[sec[3:0]];
reg  [3:0] d_sec;
always @(*) begin
	d_sec = 4'd9;
	for (i = 8; i >= 1; i = i - 1) if (dirty[i]) d_sec = i[3:0];
end

task io_go(input [3:0] s, input rd);
	begin
		io_sec  <= s;
		io_rd   <= rd;
		io_busy <= 1'b1;
		if (rd) sd_rd <= tag_1h; else sd_wr <= tag_1h;
		io_st   <= IO_REQ;
	end
endtask

always @(posedge clk) begin
	ack_d  <= sd_ack;
	sd_lba <= {20'd0, 1'b0, ts, 3'd0} + {24'd0, ts} + {28'd0, io_s0};

	case (io_st)
	IO_IDLE:
		if (|dirty) begin
			io_go(d_sec, 1'b0);
			dirty[d_sec] <= 1'b0;
		end else if (drv_def && disk && ctl[2] && !tag_ok && !hold && !seeking) begin
			tag_drv  <= drv;
			tag_cyl  <= cyl;
			tag_side <= side;
			valid    <= 9'd0;
			nxt      <= (sect >= SPT - 1) ? 4'd1 : sect + 4'd2;
		end else if (tag_ok && on_disk && ctl[2] && !seeking && st != S_WTIDX && st != S_WT) begin
			if (want) io_go(sec[3:0], 1'b1);
			else begin
				nxt <= (nxt == SPT) ? 4'd1 : nxt + 4'd1;
				if (!valid[nxt] && !(wr_here && nxt == sec[3:0])) io_go(nxt, 1'b1);
			end
		end
	IO_REQ: if (sd_ack) begin
		sd_rd <= 3'd0;
		sd_wr <= 3'd0;
		io_st <= IO_XFER;
	end
	default: if (ack_d && !sd_ack) begin
		if (io_rd) valid[io_sec] <= 1'b1;
		io_busy <= 1'b0;
		io_st   <= IO_IDLE;
	end
	endcase

	for (i = 1; i <= SPT; i = i + 1)
		if (done_set[i]) begin valid[i] <= 1'b1; dirty[i] <= 1'b1; end

	if (|(mnt_new & tag_1h)) begin
		tag_drv <= 2'd3;
		valid   <= 9'd0;
		dirty   <= 9'd0;
	end
end

assign led = (ctl[2] && drv_def) || io_busy;

endmodule

module trump_trkbuf #(
	parameter WIDE = 0
)(
	input             clk,
	input [12-WIDE:0] a_a,
	input      [12:0] a_b,
	input [7+8*WIDE:0] d_a,
	input       [7:0] d_b,
	input             we_a, we_b,
	output [7+8*WIDE:0] q_a,
	output      [7:0] q_b
);
generate
if (WIDE) begin : wide
	reg odd = 1'b0;
	wire [7:0] q0, q1;
	always @(posedge clk) odd <= a_b[0];
	assign q_b = odd ? q1 : q0;
	trump_dpram #(12, 2304) even_m(clk, a_a, d_a[7:0],            we_a, q_a[7:0],            a_b[12:1], d_b, we_b && !a_b[0], q0);
	trump_dpram #(12, 2304) odd_m (clk, a_a, d_a[7+8*WIDE:8*WIDE], we_a, q_a[7+8*WIDE:8*WIDE], a_b[12:1], d_b, we_b &&  a_b[0], q1);
end else begin : narrow
	trump_dpram #(13, 4608) bytes(clk, a_a, d_a, we_a, q_a, a_b, d_b, we_b, q_b);
end
endgenerate
endmodule

module trump_dpram #(
	parameter AW = 13,
	parameter WORDS = 4608
)(
	input               clk,
	input      [AW-1:0] a_a,
	input         [7:0] d_a,
	input               we_a,
	output reg    [7:0] q_a,
	input      [AW-1:0] a_b,
	input         [7:0] d_b,
	input               we_b,
	output reg    [7:0] q_b
);
(* ramstyle = "no_rw_check" *) reg [7:0] mem[0:WORDS-1];
always @(posedge clk) begin
	if (we_a) begin mem[a_a] <= d_a; q_a <= d_a; end
	else q_a <= mem[a_a];
end
always @(posedge clk) begin
	if (we_b) begin mem[a_b] <= d_b; q_b <= d_b; end
	else q_b <= mem[a_b];
end
endmodule
