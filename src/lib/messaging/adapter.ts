export type OtpMessage = {
  restaurantId: string;
  phone: string;
  body: string;
};

/** SMS or WhatsApp delivery plugs in here. The code stays on the server. */
export type MessagingAdapter = {
  send(message: OtpMessage): Promise<void>;
};

const adapters: MessagingAdapter[] = [];

export function registerMessagingAdapter(adapter: MessagingAdapter) {
  adapters.push(adapter);
}

export function clearMessagingAdapters() {
  adapters.length = 0;
}

export function hasMessagingAdapter() {
  return adapters.length > 0;
}

export function verificationMessage(code: string) {
  return `Your verification code is ${code}. It expires in 10 minutes.`;
}

export async function deliverOtp(message: OtpMessage) {
  await Promise.all(adapters.map((adapter) => adapter.send(message)));
}
