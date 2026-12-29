/** One UPI link for one bill. The amount is a single paise value, not a sum. */
export function upiPayLink(input: {
  vpa: string;
  payeeName: string;
  amountPaise: number;
  billNo: string;
}): string {
  const whole = Math.trunc(input.amountPaise / 100);
  const fraction = String(Math.abs(input.amountPaise % 100)).padStart(2, "0");
  const params = new URLSearchParams({
    pa: input.vpa,
    pn: input.payeeName,
    am: `${whole}.${fraction}`,
    cu: "INR",
    tn: input.billNo,
  });
  return `upi://pay?${params.toString()}`;
}
