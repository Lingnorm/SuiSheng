import {EditorView} from '@codemirror/view'
import {EditorState, EditorSelection} from '@codemirror/state'

const content = document.getElementById('content')
const elements = {
    field: '<input>', search: '<input type="search">', caret: '<input>', empty: '<input>',
    deferred: '<textarea></textarea>', rerender: '<input>', discarded: '<input>',
    area: '<textarea></textarea>', readonly: '<input readonly>', disabled: '<input disabled>',
    areaRO: '<textarea readonly></textarea>', password: '<input type="password">',
    button: '<button>按钮</button>', page: '<div tabindex="0"></div>',
    rich: '<div contenteditable="true"></div>', emptyRich: '<div contenteditable="true"></div>',
    richBox: '<div role="textbox" contenteditable="true"></div>',
    plain: '<div contenteditable="plaintext-only"></div>',
    box: '<div role="textbox" tabindex="0"></div>',
    richRO: '<div role="textbox" aria-readonly="true" tabindex="0"></div>',
    nested: '<div contenteditable="true"><b>前🙂后</b></div>'
}
let view, node, returns = 0, attempts = 0
document.addEventListener('keydown', e => { if (e.key === 'Enter') returns++ })
document.addEventListener('beforeinput', () => { attempts++ })

function codeMirror(name) {
    const lines = name === 'cmLines', empty = name === 'cmEmpty'
    const doc = empty ? '' : lines ? '首行\n前🙂后\n尾行' : '前🙂后'
    const pos = empty ? 0 : lines ? 4 : 1
    const selection = EditorSelection.single(pos, pos + (name === 'cmCaret' || empty ? 0 : 2))
    const extensions = name === 'cmRO' ? [
        EditorView.editable.of(false), EditorState.readOnly.of(true),
        EditorView.contentAttributes.of({tabindex: '0'})
    ] : []
    view = new EditorView({parent: content, doc, selection, extensions})
    view.focus()
    node = view.contentDOM
}

function control(name) {
    content.innerHTML = elements[name]
    node = content.firstChild
    const text = name.startsWith('empty') ? '' : '前🙂后'
    if ('value' in node) node.value = text
    else if (name !== 'nested') node.textContent = text
    node.focus()
    if (name === 'deferred') {
        node.addEventListener('input', ({target}) => {
            const end = target.selectionEnd
            target.setSelectionRange(0, 0)
            setTimeout(() => target.setSelectionRange(end, end), 340)
        })
    } else if (name === 'rerender') {
        node.addEventListener('input', () => {
            const next = node.cloneNode(false)
            next.value = node.value
            node.replaceWith(next)
            node = next
            next.focus()
        })
    } else if (name === 'discarded') {
        node.addEventListener('beforeinput', event => event.preventDefault())
    }
    if (node.setSelectionRange && !node.disabled) {
        node.setSelectionRange(1, name === 'caret' ? 1 : 3)
    } else if (node.isContentEditable && text.length) {
        const child = name === 'nested' ? node.firstChild.firstChild : node.firstChild
        window.getSelection().setBaseAndExtent(child, 1, child, 3)
    }
}

window.sample = name => {
    if (name === 'value') return JSON.stringify(view ? view.state.doc.toString() : node.value ?? node.innerText)
    if (name === 'returns') return String(returns)
    if (name === 'attempts') return String(attempts)
    if (name === 'move') {
        if (view) view.dispatch({selection: {anchor: 0}})
        else node.setSelectionRange(0, 0)
        return 'ready'
    }
    view?.destroy()
    attempts = 0
    view = null
    content.replaceChildren()
    if (name.startsWith('cm')) codeMirror(name)
    else control(name)
    return 'ready'
}
