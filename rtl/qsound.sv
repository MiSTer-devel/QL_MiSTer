module qsound
(
	input             clk,
	input             reset,
	input             opt_2mhz,
	input             wr_stb,
	input             sel,
	input             a12,
	input             a1,
	input       [1:0] ds,
	input      [15:0] din,
	output reg [15:0] dout,
	output      [7:0] ch_a, ch_b, ch_c
);

reg [6:0] div = 7'd0;
reg       cen = 1'b0;
always @(posedge clk) begin
	cen <= (div == 7'd0);
	div <= (div == 7'd0) ? (opt_2mhz ? 7'd41 : 7'd111) : div - 7'd1;
end

reg [7:0] ora, ddra, orb, ddrb;
reg       cra2, crb2;
reg [3:0] ay_a;
reg [7:0] ay_d;
reg       ay_wr, bus_d;
wire [7:0] ay_q;

wire [7:0] pa_o = ora | ~ddra;
wire [7:0] pb_o = orb | ~ddrb;
wire bc1  = pb_o[0] && ddrb[0];
wire bdir = pb_o[2] && ddrb[2];

always @(posedge clk) begin
	ay_wr <= 1'b0;
	bus_d <= bdir && !bc1;
	if (bdir &&  bc1) ay_a <= pa_o[3:0];
	if (bdir && !bc1 && !bus_d) begin ay_d <= pa_o; ay_wr <= 1'b1; end
	if (wr_stb && sel && !a12) begin
		if (ds[1]) case ({a1, a1 ? crb2 : cra2})
			2'b00: ddra <= din[15:8];
			2'b01: ora  <= din[15:8];
			2'b10: ddrb <= din[15:8];
			2'b11: orb  <= din[15:8];
		endcase
		if (ds[0]) begin if (a1) crb2 <= din[2]; else cra2 <= din[2]; end
	end
	if (wr_stb && sel && a12) begin
		if (!a1) ay_a <= ds[1] ? din[11:8] : din[3:0];
		else begin ay_d <= ds[1] ? din[15:8] : din[7:0]; ay_wr <= 1'b1; end
	end
	if (reset) begin
		ora <= 8'd0; ddra <= 8'd0; orb <= 8'd0; ddrb <= 8'd0;
		cra2 <= 1'b0; crb2 <= 1'b0; ay_a <= 4'd0; ay_wr <= 1'b0;
	end
	dout <= a12 ? {ay_q, ay_q} :
	        a1  ? {crb2 ? pb_o : ddrb, 5'd0, crb2, 2'd0} :
	              {cra2 ? ((bc1 && !bdir) ? ((ora & ddra) | (ay_q & ~ddra)) : pa_o) : ddra, 5'd0, cra2, 2'd0};
end

jt49 ay
(
	.rst_n   ( !reset  ),
	.clk     ( clk     ),
	.clk_en  ( cen     ),
	.addr    ( ay_a    ),
	.cs_n    ( 1'b0    ),
	.wr_n    ( !ay_wr  ),
	.din     ( ay_d    ),
	.sel     ( 1'b1    ),
	.dout    ( ay_q    ),
	.sound   (         ),
	.A       ( ch_a    ),
	.B       ( ch_b    ),
	.C       ( ch_c    ),
	.sample  (         ),
	.IOA_in  ( 8'hFF   ),
	.IOA_out (         ),
	.IOA_oe  (         ),
	.IOB_in  ( 8'hFF   ),
	.IOB_out (         ),
	.IOB_oe  (         )
);

endmodule
