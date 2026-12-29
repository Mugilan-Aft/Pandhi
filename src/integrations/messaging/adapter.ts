export type TemplateParams = Record<string, string>;

export type SentMessage = {
  providerId: string;
  costPaise: number | null;
};

export interface MessagingAdapter {
  send(
    templateId: string,
    to: string,
    params: TemplateParams,
  ): Promise<SentMessage>;
}
