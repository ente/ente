use llama_cpp_2::model::LlamaModel;
use llama_cpp_2::token::LlamaToken;
use llama_cpp_2::token_type::LlamaTokenAttr;

pub(super) fn single_token(model: &LlamaModel, text: &str) -> Option<LlamaToken> {
    let vocab = model.vocab();
    match vocab.tokenize(text.as_bytes(), false, true).as_slice() {
        [token] if vocab.token_to_piece(*token, true, None) == text.as_bytes() => Some(*token),
        _ => None,
    }
}

pub(super) fn specials(model: &LlamaModel) -> super::tools::Specials {
    let vocab = model.vocab();
    let piece = |token| String::from_utf8(vocab.token_to_piece(token, true, None)).ok();
    let tokens = (0..vocab.n_tokens())
        .map(LlamaToken)
        .filter_map(|token| {
            let attrs = vocab.attr(token);
            if vocab.is_control(token)
                || vocab.is_eog(token)
                || attrs.contains(LlamaTokenAttr::Unknown)
            {
                return piece(token);
            }
            if attrs.contains(LlamaTokenAttr::UserDefined) {
                return piece(token).filter(|text| text.starts_with('<') && text.ends_with('>'));
            }
            None
        })
        .chain(
            [vocab.bos(), vocab.eos()]
                .into_iter()
                .filter(|token| token.0 >= 0)
                .filter_map(piece),
        );
    super::tools::Specials::new(tokens)
}
